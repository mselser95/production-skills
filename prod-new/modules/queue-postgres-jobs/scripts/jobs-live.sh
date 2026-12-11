#!/usr/bin/env bash
# jobs-live.sh - the job queue against a REAL PostgreSQL: the pinned image of db-postgres (db/image.lock), by digest.
#
#   jobs-live.sh [--keep] [--drivers]   Needs docker. NOT part of the hermetic selftest (it starts a server).
#
# --drivers runs the DRIVER LANE instead of the SQL cases: the pgx and the psycopg driver, built and run against the same server, the same
# cases under the same names (driver-*), one container per driver sharing the server's loopback (no other network). It needs the caches
# jobs-drivers-fetch.sh filled (JOBS_DRIVER_CACHE) and JOBS_DRIVER_IMAGE (an image with Go and Python 3.14, by digest or image id).
#
# Starts ONE container (named jobslive-<pid>, --cpus 2, tmpfs data, fsync off, a random password made at run time), applies
# jobs/migrations/*.sql, and runs the cases below, one `PASS name` / `FAIL name (want ... got ...)` line each. The last line is
# `jobs-live: N FAIL (P PASS)`; exit 0 only when N is 0. A watchdog stops the run at 115 s. Cleanup removes the container by
# id (and the image only if THIS run pulled it, by digest); every queue it uses is named live-*.
#
# The image is pulled by digest only when absent, and only with at least 90 GB free (`df -g ~`).
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"
mig=""
[[ -d "$here/../jobs/migrations" ]] && mig="$here/../jobs/migrations"
lock=""
for f in "${JOBS_DB_LOCK:-}" "$here/../db/image.lock" "$here/../../db-postgres/db/image.lock"; do
  [[ -n $f && -f $f ]] && { lock="$f"; break; }
done
[[ -n $mig && -n $lock ]] || { echo "jobs-live: need jobs/migrations and db/image.lock (JOBS_DB_LOCK=path overrides)"; exit 2; }
command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 || { echo "jobs-live: docker is not available"; exit 2; }
val() { sed -n "s/^$1 = //p" "$lock" | head -1; }
ref="$(val postgres.image):$(val postgres.tag)@$(val postgres.digest)"
digest="$(val postgres.digest)"

keep=0; drivers=0
for a in "$@"; do case "$a" in --keep) keep=1 ;; --drivers) drivers=1 ;; *) echo "jobs-live: unknown argument $a"; exit 2 ;; esac; done
interrupted=0; cid=""; pulled=0; watch=""; scratch=""
cleanup() {
  [[ -n $watch ]] && kill "$watch" 2>/dev/null
  if [[ -n $scratch ]]; then
    for o in "$scratch"/go.out "$scratch"/py.out; do [[ -f $o && $interrupted -eq 1 ]] && { echo "--- tail of $(basename "$o") at the interruption"; tail -n 6 "$o"; }; done
    rm -rf "$scratch"
  fi
  jobs -p | xargs kill 2>/dev/null
  [[ -n ${pwdir:-} ]] && rm -rf -- "$pwdir"
  if [[ -n $cid && $keep -eq 0 ]]; then docker rm -f -v "$cid" >/dev/null 2>&1; fi
  if [[ $pulled -eq 1 && $keep -eq 0 ]]; then docker rmi "postgres@$digest" >/dev/null 2>&1; fi
}
trap cleanup EXIT
trap 'echo "jobs-live: interrupted"; interrupted=1; exit 130' INT TERM
( sleep 115; echo "jobs-live: watchdog 115 s"; kill -TERM $$ ) & watch=$!   # the 2-minute budget

if ! docker image inspect "postgres@$digest" >/dev/null 2>&1; then
  free="$(df -g ~ | awk 'NR==2{print $4}')"
  [[ ${free:-0} -ge 90 ]] || { echo "jobs-live: image absent and only ${free:-?} GB free (need 90)"; exit 2; }
  docker pull "$ref" >/dev/null 2>&1 || { echo "jobs-live: pull failed"; exit 2; }
  pulled=1
fi
pw="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
# the password reaches the server as a FILE (POSTGRES_PASSWORD_FILE), never `docker run -e` (argv and `docker inspect` show it): the file
# sits in a private 0700 directory and is bind-mounted by itself, so only the container (uid 999) can read it.
pwdir="$(mktemp -d "${TMPDIR:-/tmp}/jobslive-pw.XXXXXX")"; printf '%s' "$pw" > "$pwdir/pw"; chmod 0644 "$pwdir/pw"
cid="$(docker run -d --cpus 2 --network none --name "jobslive-$$" -v "$pwdir/pw:/run/pgpw:ro" -e POSTGRES_PASSWORD_FILE=/run/pgpw --tmpfs /var/lib/postgresql:rw,mode=1777 \
  "postgres@$digest" -c fsync=off -c synchronous_commit=off -c max_connections=60 2>/dev/null)" || { echo "jobs-live: container start failed"; exit 2; }
for _ in $(seq 1 60); do docker exec "$cid" pg_isready -q -h 127.0.0.1 -U postgres 2>/dev/null && break; sleep 0.5; done
psqlc() { docker exec -i "$cid" psql -X -q -v ON_ERROR_STOP=1 -U postgres -d jobs -At "$@"; }
docker exec "$cid" createdb -U postgres jobs || { echo "jobs-live: createdb failed"; exit 2; }

p=0; f=0
pass() { echo "PASS $1"; p=$((p + 1)); }
bad() { echo "FAIL $1 ${2:-}"; f=$((f + 1)); }
eq() { if [[ $2 == "$3" ]]; then pass "$1"; else bad "$1" "(want '$3' got '$2')"; fi; }
q() { psqlc -c "$1" 2>&1; }

# 0. the migrations apply, in order, each in one transaction
ok=1
for m in "$mig"/*.sql; do psqlc -1 <"$m" >/dev/null 2>&1 || { ok=0; echo "  migration refused: $m"; }; done
eq migrations-apply "$ok" 1
[[ $ok -eq 1 ]] || { echo "jobs-live: $((f)) FAIL ($p PASS)"; exit 1; }
eq server-version "$(q 'SHOW server_version' | cut -d. -f1)" "$(val postgres.server_version | cut -d. -f1)"

if [[ $drivers -eq 1 ]]; then
  image="${JOBS_DRIVER_IMAGE:-}"
  [[ $image =~ ^(.+@)?sha256:[0-9a-f]{64}$ ]] || { echo "jobs-live: --drivers needs JOBS_DRIVER_IMAGE as a digest ref or an image id (sha256:...)"; exit 2; }
  cache="${JOBS_DRIVER_CACHE:-$HOME/.cache/queue-postgres-jobs-drivers}"
  [[ -d $cache/gomod && -d $cache/wheelhouse ]] || { echo "jobs-live: no driver caches in $cache: run scripts/jobs-drivers-fetch.sh (needs the network, once)"; exit 2; }
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/jobslive.XXXXXX")"
  cp -R "$here/../jobs" "$scratch/jobs"; mkdir -p "$scratch/pydeps"; chmod -R a+rwX "$scratch"
  for lang in go py; do   # one database per driver: the same cases and queue names, no leftovers of the other driver
    docker exec "$cid" createdb -U postgres "jobs_$lang"
    for m in "$mig"/*.sql; do docker exec -i "$cid" psql -X -q -v ON_ERROR_STOP=1 -U postgres -d "jobs_$lang" -1 <"$m" >/dev/null 2>&1 || bad "migration-$lang" "$m"; done
  done
  drun() { docker run --init --rm --cpus 2 --user 1000:1000 --network "container:$cid" -e HOME=/tmp -e GOCACHE=/cache/gobuild \
    -e GOMODCACHE=/cache/gomod -e GOPROXY=off -e GOFLAGS=-modcacherw -e GOTOOLCHAIN=local -e PYTHONDONTWRITEBYTECODE=1 \
    -v "$cache:/cache" -v "$scratch:/w" "$@"; }
  gotxt="$scratch/go.out"; pytxt="$scratch/py.out"
  drun -e JOBS_DSN="postgres://postgres@127.0.0.1:5432/jobs_go?sslmode=disable" -w /w/jobs/go/pgx "$image" sh -c 'go build ./... && echo BUILD-OK && go vet -tags live ./... && echo VET-OK && go test -tags live -count=1 -v -run "^TestDriverLane$" ./...' >"$gotxt" 2>&1
  echo "# go step: ${SECONDS}s since start"
  eq go-build "$(grep -c '^BUILD-OK$' "$gotxt")" 1
  eq go-vet "$(grep -c '^VET-OK$' "$gotxt")" 1
  grep -E '^(PASS|FAIL) driver-' "$gotxt" | sed 's/^/go: /'
  p=$((p + $(grep -cE '^PASS driver-' "$gotxt"))); f=$((f + $(grep -cE '^FAIL driver-' "$gotxt")))
  [[ $(grep -c '^driver-lane(go): ' "$gotxt") -eq 1 ]] || { bad go-lane-finished "(no summary line)"; tail -n 15 "$gotxt"; }
  drun -e JOBS_DSN="postgres://postgres@127.0.0.1:5432/jobs_py" -w /w "$image" sh -c 'pip install -q --no-index --find-links /cache/wheelhouse --require-hashes --target /w/pydeps -r jobs/py/requirements.txt && echo INSTALL-OK && python3 -B -c "import compileall,sys; sys.exit(0 if compileall.compile_dir(\"jobs/py\", quiet=1, force=True) else 1)" && echo COMPILE-OK && PYTHONPATH=/w/pydeps:/w/jobs/py python3 -B -c "import psycopg, pgjobs.worker, pgjobs.enqueue; print(\"IMPORT-OK\", psycopg.__version__)" && PYTHONPATH=/w/pydeps:/w/jobs/py python3 -B jobs/py/tests/driver_live.py' >"$pytxt" 2>&1
  echo "# py step: ${SECONDS}s since start"
  eq py-install-with-hashes "$(grep -c '^INSTALL-OK$' "$pytxt")" 1
  eq py-compile "$(grep -c '^COMPILE-OK$' "$pytxt")" 1
  eq py-import "$(grep -c '^IMPORT-OK ' "$pytxt")" 1
  grep -E '^(PASS|FAIL) driver-' "$pytxt" | sed 's/^/py: /'
  p=$((p + $(grep -cE '^PASS driver-' "$pytxt"))); f=$((f + $(grep -cE '^FAIL driver-' "$pytxt")))
  [[ $(grep -c '^driver-lane(py): ' "$pytxt") -eq 1 ]] || { bad py-lane-finished "(no summary line)"; tail -n 15 "$pytxt"; }
  echo "jobs-live: $f FAIL ($p PASS)"
  [[ $f -eq 0 ]]
  exit
fi

psqlc >/dev/null <<'SQL'
CREATE SCHEMA live;
CREATE TABLE live.claims (job_id bigint NOT NULL, attempt int NOT NULL, worker text NOT NULL, PRIMARY KEY (job_id, attempt));
-- a worker: claim, COMMIT (the lease is durable), record the claim, work a moment, complete. Each step is its own transaction.
CREATE PROCEDURE live.work(p_queue text, p_owner text, p_idle_exit integer) LANGUAGE plpgsql AS $$
DECLARE j jobs.job; idle integer := 0;
BEGIN
  LOOP
    SELECT * INTO j FROM jobs.claim(p_queue, p_owner, interval '60 seconds', 1);
    COMMIT;
    IF j.id IS NULL THEN
      idle := idle + 1;
      EXIT WHEN idle >= p_idle_exit;
      PERFORM pg_sleep(0.02);
      CONTINUE;
    END IF;
    idle := 0;
    INSERT INTO live.claims VALUES (j.id, j.attempts, p_owner);
    COMMIT;
    PERFORM pg_sleep(random() * 0.004);
    PERFORM jobs.complete(j.id, p_owner, j.attempts);
    COMMIT;
  END LOOP;
END $$;
SQL

# 1. N concurrent workers never claim the same job (the uniqueness record is live.claims with PRIMARY KEY (job, attempt))
q "SELECT count(jobs.enqueue('live-conc', 'k', jsonb_build_object('n', g))) FROM generate_series(1, 400) g" >/dev/null
wp=()
for w in 1 2 3 4 5 6 7 8; do psqlc -c "CALL live.work('live-conc', 'w$w', 25)" >"${TMPDIR:-/tmp}/jobslive-$$-w$w.log" 2>&1 & wp+=("$!"); done
wait ${wp[@]+"${wp[@]}"}
cat "${TMPDIR:-/tmp}"/jobslive-$$-w*.log | grep -i "error\|duplicate" | head -3
rm -f "${TMPDIR:-/tmp}"/jobslive-$$-w*.log
eq concurrent-claims-recorded-once "$(q "SELECT count(*) || '/' || count(DISTINCT job_id) || '/' || max(attempt) FROM live.claims")" "400/400/1"
eq concurrent-all-done "$(q "SELECT count(*) FROM jobs.job WHERE queue = 'live-conc' AND state = 'done' AND attempts = 1")" 400
eq concurrent-more-than-one-worker "$(q "SELECT (count(DISTINCT worker) > 1)::text FROM live.claims")" true

# 2. a worker killed mid-run: the job is re-delivered AFTER the lease expires, never before; the dead worker's late complete is refused
q "SELECT jobs.enqueue('live-kill', 'k')" >/dev/null
( psqlc <<'SQL' >/dev/null 2>&1
SELECT id FROM jobs.claim('live-kill', 'crasher', interval '2 seconds', 1);
SELECT pg_sleep(300);
SQL
) & crash=$!
for _ in $(seq 1 40); do [[ "$(q "SELECT state FROM jobs.job WHERE queue = 'live-kill'")" == running ]] && break; sleep 0.1; done
q "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE query LIKE '%pg_sleep(300)%' AND pid <> pg_backend_pid()" >/dev/null
kill "$crash" 2>/dev/null
eq killed-job-stays-leased "$(q "SELECT state || '/' || attempts FROM jobs.job WHERE queue = 'live-kill'")" "running/1"
eq not-redelivered-before-lease-expiry "$(q "SELECT count(*) FROM jobs.reap()") $(q "SELECT count(*) FROM jobs.claim('live-kill', 'survivor', interval '30 seconds', 1)")" "0 0"
sleep 2.5
eq expired-lease-is-reaped-to-ready "$(q "SELECT new_state FROM jobs.reap()")" ready
eq redelivered-on-attempt-2 "$(q "SELECT attempts || '/' || lease_owner FROM jobs.claim('live-kill', 'survivor', interval '30 seconds', 1)")" "2/survivor"
eq late-complete-of-dead-attempt-refused "$(q "SELECT jobs.complete(id, 'crasher', 1) FROM jobs.job WHERE queue = 'live-kill'")" f
eq current-attempt-completes "$(q "SELECT jobs.complete(id, 'survivor', 2) FROM jobs.job WHERE queue = 'live-kill'")" t

# 2b. the fence is the ATTEMPT too: the SAME owner re-claims after expiry; its stale attempt 1 cannot finish attempt 2
q "SELECT jobs.enqueue('live-fence', 'k')" >/dev/null
q "SELECT id FROM jobs.claim('live-fence', 'same', interval '1 second', 1)" >/dev/null
sleep 1.3
q "SELECT count(*) FROM jobs.reap()" >/dev/null
q "SELECT id FROM jobs.claim('live-fence', 'same', interval '30 seconds', 1)" >/dev/null
eq stale-attempt-of-the-same-owner-refused "$(q "SELECT jobs.complete(id, 'same', 1) FROM jobs.job WHERE queue = 'live-fence'")" f
eq stale-attempt-fail-refused "$(q "SELECT coalesce(jobs.fail(id, 'same', 1, 'late', interval '0 seconds'), 'NULL') FROM jobs.job WHERE queue = 'live-fence'")" NULL
eq current-attempt-of-the-same-owner-completes "$(q "SELECT jobs.complete(id, 'same', 2) FROM jobs.job WHERE queue = 'live-fence'")" t

# 3. transactional enqueue: a rolled back business transaction leaves no job, a committed one leaves exactly one
psqlc >/dev/null <<'SQL'
BEGIN; SELECT jobs.enqueue('live-tx', 'a'); ROLLBACK;
BEGIN; SELECT jobs.enqueue('live-tx', 'b'); COMMIT;
SQL
eq enqueue-rolled-back-leaves-no-job "$(q "SELECT count(*) FROM jobs.job WHERE queue = 'live-tx' AND kind = 'a'")" 0
eq enqueue-committed-leaves-one-job "$(q "SELECT count(*) FROM jobs.job WHERE queue = 'live-tx' AND kind = 'b'")" 1

# 4. max attempts -> dead; a non-retryable error -> dead at once; an expired lease with no attempts left -> dead
q "SELECT jobs.enqueue('live-dead', 'k', '{}', now(), 0::smallint, 3)" >/dev/null
st=""
for _ in 1 2 3; do
  st="$st$(q "SELECT jobs.fail(id, 'w', attempts, 'boom', interval '0 seconds') FROM jobs.claim('live-dead', 'w', interval '30 seconds', 1)") "
done
eq third-failure-is-dead "$st" "ready ready dead "
eq dead-job-keeps-error-and-attempts "$(q "SELECT attempts || '/' || last_error || '/' || (finished_at IS NOT NULL) FROM jobs.job WHERE queue = 'live-dead'")" "3/boom/true"
eq dead-job-is-not-claimed "$(q "SELECT count(*) FROM jobs.claim('live-dead', 'w', interval '30 seconds', 1)")" 0
q "SELECT jobs.enqueue('live-perm', 'k')" >/dev/null
eq non-retryable-dies-at-once "$(q "SELECT jobs.fail(id, 'w', attempts, 'bad input', interval '0 seconds', false) FROM jobs.claim('live-perm', 'w', interval '30 seconds', 1)")" dead
q "SELECT jobs.enqueue('live-lease-dead', 'k', '{}', now(), 0::smallint, 1)" >/dev/null
q "SELECT id FROM jobs.claim('live-lease-dead', 'w', interval '1 second', 1)" >/dev/null
sleep 1.3
eq expired-lease-without-attempts-is-dead "$(q "SELECT new_state FROM jobs.reap()")" dead
rq="$(q "SELECT jobs.requeue(id) FROM jobs.job WHERE queue = 'live-perm'")"
eq requeue-revives-dead-with-fresh-attempts "$rq/$(q "SELECT state || attempts FROM jobs.job WHERE queue = 'live-perm'")" "t/ready0"

# 5. a unique key refuses a duplicate of an ACTIVE job, and frees the key when the job is done
a="$(q "SELECT jobs.enqueue('live-uniq', 'k', '{}', now(), 0::smallint, 5, 'same')")"
b="$(q "SELECT coalesce(jobs.enqueue('live-uniq', 'k', '{}', now(), 0::smallint, 5, 'same')::text, 'REFUSED')")"
eq unique-key-refuses-duplicate "$([[ -n $a ]] && echo first-ok) $b" "first-ok REFUSED"
eq unique-key-is-per-queue "$(q "SELECT (jobs.enqueue('live-uniq-2', 'k', '{}', now(), 0::smallint, 5, 'same') IS NOT NULL)::text")" true
q "SELECT jobs.complete(id, 'w', attempts) FROM jobs.claim('live-uniq', 'w', interval '30 seconds', 1)" >/dev/null
eq unique-key-free-after-done "$(q "SELECT (jobs.enqueue('live-uniq', 'k', '{}', now(), 0::smallint, 5, 'same') IS NOT NULL)::text")" true

# 6. a scheduled job is not claimed before run_at
q "SELECT jobs.enqueue('live-sched', 'k', '{}', now() + interval '2 seconds')" >/dev/null
eq scheduled-not-claimed-early "$(q "SELECT count(*) FROM jobs.claim('live-sched', 'w', interval '30 seconds', 1)")" 0
eq scheduled-counted-not-ready "$(q "SELECT ready || '/' || scheduled FROM jobs.ready_age WHERE queue = 'live-sched'")" "0/1"
sleep 2.2
eq scheduled-claimed-after-run-at "$(q "SELECT count(*) FROM jobs.claim('live-sched', 'w', interval '30 seconds', 1)")" 1

# 7. priority first, then run_at, then id
q "SELECT jobs.enqueue('live-prio', 'low', '{}', now() - interval '3 seconds', 0::smallint),
          jobs.enqueue('live-prio', 'high', '{}', now() - interval '1 second', 10::smallint),
          jobs.enqueue('live-prio', 'older-low', '{}', now() - interval '9 seconds', 0::smallint),
          jobs.enqueue('live-prio', 'lowest', '{}', now() - interval '9 seconds', -5::smallint)" >/dev/null
order=""
for _ in 1 2 3 4; do order="$order$(q "SELECT kind FROM jobs.claim('live-prio', 'w', interval '30 seconds', 1)")," ; done
eq claim-order-priority-then-age "$order" "high,older-low,low,lowest,"

# 8. the state machine: the database refuses every transition outside the table, and a lease on a job that is not running
q "SELECT jobs.enqueue('live-guard', 'k')" >/dev/null
q "SELECT jobs.complete(id, 'w', attempts) FROM jobs.claim('live-guard', 'w', interval '30 seconds', 1)" >/dev/null
r="$(q "UPDATE jobs.job SET state = 'ready', finished_at = NULL WHERE queue = 'live-guard'")"
eq done-to-ready-refused "$([[ $r == *"not allowed"* ]] && echo refused)" refused
r="$(q "UPDATE jobs.job SET state = 'dead' WHERE queue = 'live-sched'")"
eq terminal-state-needs-finish-time "$([[ $r == *"job_finished_iff_terminal"* ]] && echo refused)" refused
q "SELECT jobs.enqueue('live-guard2', 'k')" >/dev/null
r="$(q "UPDATE jobs.job SET state = 'running' WHERE queue = 'live-guard2'")"
eq running-without-lease-refused "$([[ $r == *"job_lease_iff_running"* ]] && echo refused)" refused
r="$(q "SELECT jobs.enqueue('live-guard2', 'k', '{}', now(), 0::smallint, 0)")"
eq unbounded-or-zero-max-attempts-refused "$([[ $r == *"max_attempts"* ]] && echo refused)" refused

# 9. heartbeat extends the lease; the job is not reaped while it beats; a stale attempt cannot beat
q "SELECT jobs.enqueue('live-beat', 'k')" >/dev/null
q "SELECT id FROM jobs.claim('live-beat', 'hb', interval '2 seconds', 1)" >/dev/null
eq heartbeat-accepted "$(q "SELECT jobs.heartbeat(id, 'hb', 1, interval '6 seconds') FROM jobs.job WHERE queue = 'live-beat'")" t
eq heartbeat-of-stale-attempt-refused "$(q "SELECT jobs.heartbeat(id, 'hb', 7, interval '6 seconds') FROM jobs.job WHERE queue = 'live-beat'")" f
eq heartbeat-never-shortens "$(q "SELECT jobs.heartbeat(id, 'hb', 1, interval '1 second') FROM jobs.job WHERE queue = 'live-beat'")" t
sleep 3
eq beating-job-not-reaped "$(q "SELECT count(*) FROM jobs.reap()")" 0
eq beating-job-completes "$(q "SELECT jobs.complete(id, 'hb', 1) FROM jobs.job WHERE queue = 'live-beat'")" t

# 10. the claim uses the partial index: 30000 finished jobs and 300 ready ones; the planner reaches the ready ones through job_claim_idx
psqlc >/dev/null <<'SQL'
INSERT INTO jobs.job (queue, kind, state, attempts, finished_at, created_at)
  SELECT 'live-idx', 'k', 'done', 1, now() - interval '1 hour', now() - interval '2 hours' FROM generate_series(1, 30000);
INSERT INTO jobs.job (queue, kind, run_at) SELECT 'live-idx', 'k', now() - interval '1 minute' FROM generate_series(1, 300);
ANALYZE jobs.job;
SQL
plan="$(psqlc -c "EXPLAIN (COSTS OFF) SELECT id FROM jobs.job WHERE queue = 'live-idx' AND state = 'ready' AND run_at <= now() ORDER BY priority DESC, run_at, id LIMIT 1 FOR UPDATE SKIP LOCKED")"
eq claim-plan-uses-partial-index "$([[ $plan == *"Index Scan using job_claim_idx"* && $plan != *"Seq Scan"* ]] && echo index)" index
before="$(q "SELECT idx_scan FROM pg_stat_user_indexes WHERE indexrelname = 'job_claim_idx'")"
psqlc >/dev/null <<'SQL'
SELECT id FROM jobs.claim('live-idx', 'w', interval '30 seconds', 5);
SELECT pg_stat_force_next_flush();
SQL
after="$(q "SELECT idx_scan FROM pg_stat_user_indexes WHERE indexrelname = 'job_claim_idx'")"
eq claim-function-scans-job-claim-idx "$([[ $after -gt $before ]] && echo yes)" yes

# 11. retention deletes finished jobs in batches and leaves recent and active ones
q "UPDATE jobs.job SET finished_at = now() - interval '2 days' WHERE queue = 'live-idx' AND state = 'done' AND id % 1500 = 0" >/dev/null
n="$(q "SELECT count(*) FROM jobs.job WHERE queue = 'live-idx' AND state = 'done' AND finished_at < now() - interval '1 day'")"
b1="$(q "SELECT jobs.purge(interval '1 day', interval '30 days', 7)")"
rest="$(q "SELECT jobs.purge(interval '1 day', interval '30 days', 1000)")"
eq purge-deletes-in-batches "$b1/$((b1 + rest))" "7/$n"
eq purge-keeps-recent-and-active "$(q "SELECT count(*) FROM jobs.job WHERE queue = 'live-idx' AND (state = 'running' OR finished_at > now() - interval '1 day' OR state = 'ready')")" "$((30000 - n + 300))"

# 12. NOTIFY is a wake-up hint delivered on COMMIT only
( psqlc -c "LISTEN jobs" -c "SELECT pg_sleep(2.5)" -c "SELECT 1" >"${TMPDIR:-/tmp}/jobslive-$$-notify.log" 2>&1 ) & lis=$!
sleep 0.8
psqlc >/dev/null <<'SQL'
BEGIN; SELECT jobs.enqueue('live-notify-rolledback', 'k'); ROLLBACK;
SELECT jobs.enqueue('live-notify-committed', 'k');
SQL
wait "$lis"
got="$(cat "${TMPDIR:-/tmp}/jobslive-$$-notify.log")"; rm -f "${TMPDIR:-/tmp}/jobslive-$$-notify.log"
eq notify-delivered-only-after-commit "$([[ $got == *live-notify-committed* && $got != *rolledback* ]] && echo yes)" yes

echo "jobs-live: $f FAIL ($p PASS)"
[[ $f -eq 0 ]]
