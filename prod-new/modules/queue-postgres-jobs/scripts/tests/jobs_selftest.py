"""jobs_selftest.py -- the cases behind jobs-selftest.sh. See that file's header."""
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
MOD = os.path.dirname(os.path.dirname(HERE))
spec = importlib.util.spec_from_file_location("jobs_check_under_test", os.path.join(MOD, "scripts", "jobs_check.py"))
chk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(chk)

CASES = []  # (name, function returning None when the case holds else the reason it does not, precondition or None)
PYTEST = "jobs/py/tests/test_properties.py"
ENV = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", GOFLAGS="-mod=mod", GOTOOLCHAIN="local")


def have(tool):
    return lambda: shutil.which(tool) is not None


SNAP = {}


def fresh():
    """A scratch copy of the module, written from ONE read of the real tree (a bind-mounted tree is slow to re-read per case)."""
    if not SNAP:
        for dp, dn, fn in os.walk(MOD):
            dn[:] = [x for x in dn if x not in ("__pycache__", ".git")]
            for f in fn:
                if not f.endswith(".pyc"):
                    with open(os.path.join(dp, f), "rb") as fh:
                        SNAP[os.path.relpath(os.path.join(dp, f), MOD)] = (fh.read(), os.stat(os.path.join(dp, f)).st_mode)
    d = tempfile.mkdtemp(prefix="jobs-selftest-")
    dst = os.path.join(d, "mod")
    for rel, (data, mode) in SNAP.items():
        p = os.path.join(dst, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "wb") as fh:
            fh.write(data)
        os.chmod(p, mode)
    return dst


def done(dst):
    shutil.rmtree(os.path.dirname(dst), ignore_errors=True)


def rd(root, rel):
    with open(os.path.join(root, rel), encoding="utf-8") as f:
        return f.read()


def wr(root, rel, text):
    p = os.path.join(root, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w", encoding="utf-8") as f:
        f.write(text)


def edit(root, rel, old, new, count=1):
    t = rd(root, rel)
    if old not in t:
        raise AssertionError("the edit did not apply: %r not in %s" % (old[:60], rel))
    wr(root, rel, t.replace(old, new, count))


def sub(root, rel, pat, new, flags=0):
    t = rd(root, rel)
    n, k = re.subn(pat, new, t, flags=flags)
    if not k:
        raise AssertionError("the edit did not apply: /%s/ not in %s" % (pat[:60], rel))
    wr(root, rel, n)


def add(name, fn, pre=None):
    CASES.append((name, fn, pre))


def _red(rule, mut):
    def run():
        d = fresh()
        try:
            mut(d)
            found = chk.run(d)
            if not any(f.startswith(rule + ":") or f.startswith(rule + "-") for f in found):
                return "no `FAIL %s` after the break; got %s" % (rule, found[:3])
            return None
        except AssertionError as e:
            return str(e)
        finally:
            done(d)
    return run


def red(name, rule, mut):
    CASES.append(("RED %s: %s" % (rule, name), _red(rule, mut), None))


def _green(mut):
    def run():
        d = fresh()
        try:
            mut(d)
            found = chk.run(d)
            return None if not found else "an honest edit failed the check: %s" % found[:3]
        except AssertionError as e:
            return str(e)
        finally:
            done(d)
    return run


def green(name, mut):
    CASES.append(("GREEN %s" % name, _green(mut), None))


S1 = "jobs/migrations/0001_jobs_schema.sql"
S2 = "jobs/migrations/0002_jobs_functions.sql"
RD = "jobs/README.md"
OP = "jobs/OPERATIONS.md"
LV = "scripts/jobs-live.sh"
RU = "jobs/observability/alerts/jobs.rules.yml"
TE = "jobs/observability/alerts/jobs.rules.test.yml"

# ---- control and no-op ---------------------------------------------------------------------------------------------------------
add("CONTROL the unmodified module has FAIL 0", lambda: (lambda f: None if not f else "the real module fails its own check: %s" % f[:3])(chk.run(MOD)))


def _wrapper():
    r = subprocess.run(["bash", os.path.join(MOD, "scripts", "jobs-check.sh")], capture_output=True, text=True)
    last = (r.stdout.strip().splitlines() or [""])[-1]
    return None if r.returncode == 0 and last == "jobs-check: FAIL 0" else "wrapper: rc=%s last=%r" % (r.returncode, last)


add("CONTROL the shell wrapper ends `jobs-check: FAIL 0` with exit 0", _wrapper)


def _wrapper_red():
    d = fresh()
    try:
        edit(d, S2, "LIMIT p_limit\n    FOR UPDATE SKIP LOCKED)\n  UPDATE", "LIMIT p_limit\n    FOR UPDATE)\n  UPDATE")
        r = subprocess.run(["bash", os.path.join(d, "scripts", "jobs-check.sh")], capture_output=True, text=True)
        last = (r.stdout.strip().splitlines() or [""])[-1]
        return None if r.returncode == 1 and "FAIL CLAIM:" in r.stdout and last.startswith("jobs-check: FAIL ") and last != "jobs-check: FAIL 0" else "wrapper rc=%s %r" % (r.returncode, last)
    finally:
        done(d)


add("the shell wrapper exits 1 and names the rule when a rule fails", _wrapper_red)
green("NO-OP a comment in a migration changes nothing", lambda d: edit(d, S1, "CREATE SCHEMA IF NOT EXISTS jobs;", "CREATE SCHEMA IF NOT EXISTS jobs;\n-- a harmless note"))
green("NO-OP whitespace in a function body changes nothing", lambda d: edit(d, S2, "ORDER BY priority DESC, run_at, id\n    LIMIT p_limit", "ORDER BY   priority DESC,\n      run_at,   id\n    LIMIT p_limit"))
green("an honest doc edit (a new sentence in the README) passes", lambda d: edit(d, RD, "Do not use it for:", "A new honest sentence.\n\nDo not use it for:"))
green("an honest raise of a trigger number in the README passes", lambda d: edit(d, RD, "**500 jobs/s**", "**400 jobs/s**"))
green("an honest new alert runbook section appended passes", lambda d: wr(d, OP, rd(d, OP) + "\n### Extra\nAn extra note.\n"))

# ---- LAYOUT --------------------------------------------------------------------------------------------------------------------
red("a file of the module is deleted", "LAYOUT", lambda d: os.remove(os.path.join(d, OP)))
red("a file is placed outside jobs/ and scripts/", "LAYOUT", lambda d: wr(d, "extra.txt", "x"))
red("module.json claims a unit kind", "LAYOUT", lambda d: edit(d, "module.json", '"unit_kind":"none"', '"unit_kind":"database"'))
red("bytecode is left in the tree", "LAYOUT", lambda d: wr(d, "jobs/py/pgjobs/__pycache__/x.pyc", "x"))
red("module.json placement grows", "LAYOUT", lambda d: edit(d, "module.json", '"scripts/**":"root"', '"scripts/**":"root","db/**":"root"'))
# ---- MIGRATIONS ----------------------------------------------------------------------------------------------------------------
red("a migration breaks the number sequence", "MIGRATIONS", lambda d: os.rename(os.path.join(d, S2), os.path.join(d, "jobs/migrations/0003_jobs_functions.sql")))
red("a migration is not snake_case", "MIGRATIONS", lambda d: os.rename(os.path.join(d, S2), os.path.join(d, "jobs/migrations/0002_JobsFunctions.sql")))
red("a migration drops a table", "MIGRATIONS", lambda d: wr(d, S2, rd(d, S2) + "\nDROP TABLE jobs.job;\n"))
red("a migration truncates", "MIGRATIONS", lambda d: wr(d, S2, rd(d, S2) + "\nTRUNCATE jobs.job;\n"))
# ---- SCHEMA --------------------------------------------------------------------------------------------------------------------
red("the lease owner column is renamed", "SCHEMA-COLUMNS", lambda d: edit(d, S1, "  lease_owner  text,", "  lease_who    text,"))
red("the payload becomes json", "SCHEMA-COLUMNS", lambda d: edit(d, S1, "payload      jsonb", "payload      json "))
red("the unique key column is dropped", "SCHEMA-COLUMNS", lambda d: sub(d, S1, r"  unique_key   text .*\n", "", 0))
red("the last_error column is dropped", "SCHEMA-COLUMNS", lambda d: sub(d, S1, r"  last_error   text .*\n", "", 0))
red("the dead state leaves the CHECK", "SCHEMA-STATE", lambda d: edit(d, S1, "'running', 'done', 'dead')) ,", "'running', 'done')),") if False else edit(d, S1, "IN ('ready', 'running', 'done', 'dead')", "IN ('ready', 'running', 'done')"))
red("a fifth state enters the CHECK", "SCHEMA-STATE", lambda d: edit(d, S1, "IN ('ready', 'running', 'done', 'dead')", "IN ('ready', 'running', 'done', 'dead', 'held')"))
red("the lease-iff-running constraint is dropped", "SCHEMA-STATE", lambda d: sub(d, S1, r"  CONSTRAINT job_lease_iff_running CHECK \(.*?\)\),\n", "", re.S))
red("the attempts bound is dropped", "SCHEMA-STATE", lambda d: edit(d, S1, "CONSTRAINT job_attempts_bounded CHECK (attempts <= max_attempts),", ""))
red("a running job no longer needs an owner", "SCHEMA-STATE", lambda d: edit(d, S1, "state = 'running' AND lease_owner IS NOT NULL AND lease_until IS NOT NULL", "state = 'running' AND lease_until IS NOT NULL"))
red("the transition trigger is dropped", "SCHEMA-GUARD", lambda d: sub(d, S1, r"CREATE TRIGGER job_guard_transition.*?;\n", "", re.S))
red("the SQL table loses running to done", "SCHEMA-GUARD", lambda d: edit(d, S1, "('running', 'done'),", ""))
red("only the Python table allows done to ready", "SCHEMA-GUARD", lambda d: edit(d, "jobs/py/pgjobs/state.py", '    ("dead", "ready"),', '    ("dead", "ready"),\n    ("done", "ready"),'))
red("only the Go table allows done to ready", "SCHEMA-GUARD", lambda d: edit(d, "jobs/go/core/state.go", '{"dead", "ready"}:    true,', '{"dead", "ready"}:    true,\n\t{"done", "ready"}: true,'))
red("the guard refuses a same-state update (heartbeats)", "SCHEMA-GUARD", lambda d: edit(d, S1, "IF NEW.state = OLD.state THEN\n    RETURN NEW;\n  END IF;", ""))
# ---- INDEX ---------------------------------------------------------------------------------------------------------------------
red("the claim index stops being partial", "INDEX-CLAIM", lambda d: edit(d, S1, "(queue, priority DESC, run_at, id) WHERE state = 'ready';", "(queue, priority DESC, run_at, id);"))
red("the claim index loses its priority order", "INDEX-CLAIM", lambda d: edit(d, S1, "(queue, priority DESC, run_at, id)", "(queue, run_at, id)"))
red("the unique-key index covers finished jobs too", "INDEX-CLAIM", lambda d: edit(d, S1, "AND state IN ('ready', 'running');", ";"))
red("the lease index is dropped", "INDEX-CLAIM", lambda d: sub(d, S1, r"CREATE INDEX job_lease_idx.*?;\n", "", re.S))
red("the retention index is dropped", "INDEX-CLAIM", lambda d: sub(d, S1, r"CREATE INDEX job_finished_idx.*?;\n", "", re.S))
red("the hot table loses its fillfactor", "INDEX-CLAIM", lambda d: edit(d, S1, "fillfactor = 70,", ""))
# ---- CLAIM / FENCING / RETRY ------------------------------------------------------------------------------------------------------
red("claim stops skipping locked rows", "CLAIM", lambda d: edit(d, S2, "LIMIT p_limit\n    FOR UPDATE SKIP LOCKED)\n  UPDATE", "LIMIT p_limit\n    FOR UPDATE)\n  UPDATE"))
red("claim forgets run_at", "CLAIM", lambda d: edit(d, S2, "AND state = 'ready' AND run_at <= now()", "AND state = 'ready'"))
red("claim loses the priority order", "CLAIM", lambda d: edit(d, S2, "ORDER BY priority DESC, run_at, id\n    LIMIT p_limit", "ORDER BY id\n    LIMIT p_limit"))
red("claim stops counting the attempt", "CLAIM", lambda d: edit(d, S2, "attempts = j.attempts + 1, ", ""))
red("reap stops skipping locked rows", "CLAIM", lambda d: edit(d, S2, "ORDER BY lease_until LIMIT p_limit\n    FOR UPDATE SKIP LOCKED", "ORDER BY lease_until LIMIT p_limit\n    FOR UPDATE"))
red("reap sends exhausted jobs back to ready", "CLAIM", lambda d: edit(d, S2, "SET state = CASE WHEN j.attempts >= j.max_attempts THEN 'dead' ELSE 'ready' END,\n      run_at = now(),", "SET state = 'ready',\n      run_at = now(),"))
red("purge stops skipping locked rows", "CLAIM", lambda d: edit(d, S2, "ORDER BY finished_at LIMIT p_batch\n    FOR UPDATE SKIP LOCKED", "ORDER BY finished_at LIMIT p_batch\n    FOR UPDATE"))
red("enqueue stops refusing a duplicate key", "CLAIM", lambda d: edit(d, S2, "ON CONFLICT (queue, unique_key) WHERE unique_key IS NOT NULL AND state IN ('ready', 'running') DO NOTHING", ""))
red("a function of the protocol is removed", "CLAIM", lambda d: sub(d, S2, r"CREATE FUNCTION jobs\.requeue.*?\$\$;\n", "", re.S))
red("complete forgets the attempt (a stale worker could finish)", "FENCING", lambda d: edit(d, S2, "WHERE id = p_id AND state = 'running' AND lease_owner = p_owner AND attempts = p_attempt\n    RETURNING 1)\n  SELECT EXISTS (SELECT 1 FROM u);\n$$;\n\n-- fail", "WHERE id = p_id AND state = 'running' AND lease_owner = p_owner\n    RETURNING 1)\n  SELECT EXISTS (SELECT 1 FROM u);\n$$;\n\n-- fail"))
red("fail forgets the owner", "FENCING", lambda d: edit(d, S2, "WHERE id = p_id AND state = 'running' AND lease_owner = p_owner AND attempts = p_attempt\n  RETURNING state;", "WHERE id = p_id AND state = 'running' AND attempts = p_attempt\n  RETURNING state;"))
red("heartbeat can shorten a lease", "FENCING", lambda d: edit(d, S2, "greatest(lease_until, now() + p_lease)", "now() + p_lease"))
red("max_attempts has an absurd bound", "RETRY-BOUNDED", lambda d: edit(d, S1, "BETWEEN 1 AND 50", "BETWEEN 1 AND 5000"))
red("max_attempts loses its CHECK", "RETRY-BOUNDED", lambda d: edit(d, S1, " CHECK (max_attempts BETWEEN 1 AND 50)", ""))
red("fail resets the attempts", "RETRY-BOUNDED", lambda d: edit(d, S2, "lease_owner = NULL, lease_until = NULL, last_error = left(p_error, 2000)", "attempts = 0, lease_owner = NULL, lease_until = NULL, last_error = left(p_error, 2000)"))
red("fail stops killing exhausted jobs", "RETRY-BOUNDED", lambda d: edit(d, S2, "NOT p_retryable OR attempts >= max_attempts", "NOT p_retryable", 3))
red("the Python worker retries in an open loop", "RETRY-BOUNDED", lambda d: wr(d, "jobs/py/pgjobs/worker.py", rd(d, "jobs/py/pgjobs/worker.py") + "\n\ndef retry(f):\n    while True:\n        f()\n"))
red("the Go backoff loses its cap", "RETRY-BOUNDED", lambda d: edit(d, "jobs/go/core/backoff.go", "CapMs  int64 = 3_600_000", "CapMs  int64 = x"))
red("the Python enqueue stops bounding max_attempts", "RETRY-BOUNDED", lambda d: edit(d, "jobs/py/pgjobs/enqueue.py", "1 <= max_attempts <= 50", "max_attempts >= 1"))
red("the Go enqueue stops bounding max_attempts", "RETRY-BOUNDED", lambda d: edit(d, "jobs/go/pgx/enqueue.go", "o.MaxAttempts > 50", "false"))
# ---- ONE-SQL / PURE -------------------------------------------------------------------------------------------------------------
red("a Python driver updates the table itself", "ONE-SQL", lambda d: edit(d, "jobs/py/pgjobs/worker.py", "SELECT jobs.complete(", "UPDATE jobs.job SET state = 'done' -- SELECT jobs.complete("))
red("a Go driver calls an undefined function", "ONE-SQL", lambda d: edit(d, "jobs/go/pgx/worker.go", "jobs.heartbeat(", "jobs.heartbeet("))
red("the Python worker stops polling", "ONE-SQL", lambda d: edit(d, "jobs/py/pgjobs/worker.py", "POLL_S", "WAIT_S", 99))
red("the Go worker stops polling", "ONE-SQL", lambda d: edit(d, "jobs/go/pgx/worker.go", "pollEvery", "waitEvery", 99))
red("no driver calls reap", "ONE-SQL", lambda d: (edit(d, "jobs/py/pgjobs/worker.py", "jobs.reap()", "jobs.claim()"), edit(d, "jobs/go/pgx/worker.go", "jobs.reap()", "jobs.claim()")))
red("the Python lease logic imports time", "PURE", lambda d: edit(d, "jobs/py/pgjobs/lease.py", '"""Lease decisions', 'import time\n"""Lease decisions', 1) if False else wr(d, "jobs/py/pgjobs/lease.py", "import time\n" + rd(d, "jobs/py/pgjobs/lease.py")))
red("the Go lease logic imports time", "PURE", lambda d: edit(d, "jobs/go/core/lease.go", 'import "errors"', 'import (\n\t"errors"\n\t"time"\n)\n\nvar _ = time.Now'))
red("the Go backoff reads a random source", "PURE", lambda d: edit(d, "jobs/go/core/backoff.go", 'import "errors"', 'import (\n\t"errors"\n\t"math/rand"\n)\n\nvar _ = rand.Int'))
red("the Python property test imports a socket", "PURE", lambda d: edit(d, PYTEST, "import json\n", "import json\nimport socket\n"))
red("the Python property test sleeps", "PURE", lambda d: wr(d, PYTEST, rd(d, PYTEST) + "\n# time.sleep(1)\n"))
red("the Go property test imports os/exec", "PURE", lambda d: edit(d, "jobs/go/core/properties_test.go", '"encoding/json"', '"encoding/json"\n\t"os/exec"'))
# ---- PROPERTIES ----------------------------------------------------------------------------------------------------------------
red("a property is in the table but only in Python", "PROPERTIES", lambda d: sub(d, "jobs/go/core/properties_test.go", r'\tt\.Run\("lease_fencing_token".*?\n\t\}\)\n', "", re.S))
red("a property is in the table but only in Go", "PROPERTIES", lambda d: edit(d, PYTEST, "    def test_lease_fencing_token(self):", "    def test_lease_fencing_tokenx(self):"))
red("a Python test is not in the table", "PROPERTIES", lambda d: edit(d, PYTEST, "    def test_lease_fencing_token(self):", "    def test_extra(self):\n        pass\n\n    def test_lease_fencing_token(self):"))
red("a name is duplicated in the table", "PROPERTIES", lambda d: wr(d, "jobs/properties.tsv", rd(d, "jobs/properties.tsv") + "backoff_vectors\tagain\n"))
red("the table has no lease property", "PROPERTIES", lambda d: sub(d, "jobs/properties.tsv", r"^lease_.*\n", "", re.M))
# ---- LIVE-LANE / PIN -----------------------------------------------------------------------------------------------------------
red("the live lane loses the unique-key case", "LIVE-LANE", lambda d: edit(d, LV, "eq unique-key-refuses-duplicate", "eq unique-key-refuses-duplicatex"))
red("the live lane loses its watchdog", "LIVE-LANE", lambda d: edit(d, LV, "sleep 115", "sleep 1150"))
red("the live lane loses its cleanup trap", "LIVE-LANE", lambda d: edit(d, LV, "trap cleanup EXIT", "trap : EXIT"))
red("the live lane keeps a literal password", "LIVE-LANE", lambda d: edit(d, LV, 'pw="$(od -An -N16 -tx1 /dev/urandom | tr -d \' \\n\')"', 'pw="x"'))
red("the live lane loses its CPU limit", "LIVE-LANE", lambda d: edit(d, LV, "--cpus 2 --network none --name", "--cpus 8 --network none --name"))
red("the live lane loses the index case", "LIVE-LANE", lambda d: edit(d, LV, "eq claim-plan-uses-partial-index", "eq claim-plan"))
red("the live lane stops reading the lock", "LIVE-LANE", lambda d: edit(d, LV, "image.lock", "image.lck", 99))
red("the live lane loses the disk guard", "LIVE-LANE", lambda d: edit(d, LV, "-ge 90", "-ge 9"))
red("the live lane runs the image by tag", "PIN", lambda d: edit(d, LV, '"postgres@$digest" -c fsync=off', '"postgres:18" -c fsync=off'))
red("the README names an image without a digest", "PIN", lambda d: edit(d, RD, "Keep the same Postgres image as `db/image.lock`.", "Use postgres:18.7-alpine."))
red("the live lane says latest", "PIN", lambda d: wr(d, LV, rd(d, LV) + "\n# docker pull postgres:latest\n"))
red("the live lane prunes", "PIN", lambda d: wr(d, LV, rd(d, LV) + "\ndocker system prune -f\n"))
red("the live lane pulls before the disk guard", "PIN", lambda d: wr(d, LV, "docker pull x\n" + rd(d, LV)))
# ---- DRIVER-PINS / DRIVER-LANE -------------------------------------------------------------------------------------------------
GM, GS, RQ, FT = "jobs/go/pgx/go.mod", "jobs/go/pgx/go.sum", "jobs/py/requirements.txt", "scripts/jobs-drivers-fetch.sh"
red("go.mod floats pgx to latest", "DRIVER-PINS", lambda d: sub(d, GM, r"pgx/v5 v\d+\.\d+\.\d+", "pgx/v5 latest"))
red("go.mod pins pgx to a branch-like version", "DRIVER-PINS", lambda d: sub(d, GM, r"pgx/v5 v\d+\.\d+\.\d+", "pgx/v5 v5"))
red("go.sum loses the pgx hash", "DRIVER-PINS", lambda d: sub(d, GS, r"^github\.com/jackc/pgx/v5 v\S+ h1:\S+\n", "", re.M))
red("go.sum loses an indirect module's go.mod hash", "DRIVER-PINS", lambda d: sub(d, GS, r"^github\.com/jackc/puddle/v2 v\S+/go\.mod h1:\S+\n", "", re.M))
red("go.sum is emptied", "DRIVER-PINS", lambda d: wr(d, GS, ""))
red("go.sum has a truncated hash", "DRIVER-PINS", lambda d: sub(d, GS, r"(github\.com/jackc/pgx/v5 v\S+ h1:)\S{20}\S*", r"\1abc="))
red("a new module is required without a go.sum line", "DRIVER-PINS", lambda d: edit(d, GM, "require (\n\tgithub.com/jackc/pgx/v5", "require (\n\texample.com/x/y v1.2.3\n\tgithub.com/jackc/pgx/v5"))
red("psycopg is unpinned", "DRIVER-PINS", lambda d: edit(d, RQ, "psycopg==3.3.10 \\", "psycopg>=3.3.10 \\"))
red("psycopg-binary loses its hashes", "DRIVER-PINS", lambda d: sub(d, RQ, r"(psycopg-binary==3\.3\.10) \\\n(?:\s+--hash=\S+( \\)?\n?)+", r"\1\n"))
red("a hash is not 64 hex digits", "DRIVER-PINS", lambda d: edit(d, RQ, "--hash=sha256:a0c6910e905c", "--hash=sha256:zzzz"))
red("requirements.txt gains an unpinned dependency", "DRIVER-PINS", lambda d: wr(d, RQ, rd(d, RQ) + "typing-extensions\n"))
red("requirements.txt drops psycopg-binary", "DRIVER-PINS", lambda d: sub(d, RQ, r"psycopg-binary==.*", "", re.S))
red("the live lane stops requiring hashes", "DRIVER-PINS", lambda d: edit(d, LV, "--require-hashes", "--no-deps-check"))
red("the live lane may install from the network", "DRIVER-PINS", lambda d: edit(d, LV, "--no-index", "--index-url x"))
red("the live lane lets Go use the proxy", "DRIVER-PINS", lambda d: edit(d, LV, "GOPROXY=off", "GOPROXY=direct"))
red("the live lane accepts a tag as the driver image", "DRIVER-PINS", lambda d: edit(d, LV, "^(.+@)?sha256:[0-9a-f]{64}$ ]] || { echo \"jobs-live: --drivers", "^.+$ ]] || { echo \"jobs-live: --drivers"))
red("the fetch step stops requiring hashes", "DRIVER-PINS", lambda d: edit(d, FT, "pip download -q --require-hashes", "pip download -q"))
red("the fetch step stops downloading Go modules", "DRIVER-PINS", lambda d: edit(d, FT, "sh -c 'go mod download &&", "sh -c 'true &&"))
red("the driver lane test is deleted from the Go side", "DRIVER-LANE", lambda d: edit(d, "jobs/go/pgx/driver_live_test.go", 'eq("driver-max-attempts-dead"', 'eq("driver-max-attempts-deadx"'))
red("a case exists only in the Python lane", "DRIVER-LANE", lambda d: edit(d, "jobs/py/tests/driver_live.py", 'eq("driver-concurrent-all-done"', 'eq("driver-concurrent-all-done-py"'))
red("the Go lane test loses its build tag", "DRIVER-LANE", lambda d: edit(d, "jobs/go/pgx/driver_live_test.go", "//go:build live", "// no tag"))
red("no driver case kills a worker", "DRIVER-LANE", lambda d: (edit(d, "jobs/py/tests/driver_live.py", "proc.kill()", "proc.terminate()"), edit(d, "jobs/go/pgx/driver_live_test.go", "cmd.Process.Kill()", "cmd.Process.Signal(os.Interrupt)")))
red("the live lane stops vetting Go", "DRIVER-LANE", lambda d: edit(d, LV, "go vet -tags live", "go list -tags live"))
red("the live lane stops compiling Python", "DRIVER-LANE", lambda d: edit(d, LV, "compileall", "pyflakes", 99))

# ---- DOCS / ALERTS / SECRETS ---------------------------------------------------------------------------------------------------
red("the bloat section is removed", "DOCS", lambda d: edit(d, OP, "## Bloat and vacuum", "## Storage"))
red("the guarantee loses its exact words", "DOCS", lambda d: edit(d, RD, "**Exactly-once is not offered**", "Exactly-once is offered"))
red("the reversal trigger names no broker", "DOCS", lambda d: edit(d, RD, "broker-kafka", "kafka", 99))
red("the reversal triggers lose their numbers", "DOCS", lambda d: sub(d, RD, r"\*\*(?:above )?(\d)", r"**many \1"))
red("the delivery guarantee section is removed", "DOCS", lambda d: edit(d, RD, "## The delivery guarantee", "## Delivery"))
red("the ordering section loses its advice", "DOCS", lambda d: edit(d, OP, "one worker", "workers", 99))
red("an alert loses its promtool test", "ALERTS", lambda d: sub(d, TE, r"  - name: lease expiries above.*?(?=  - name: absent)", "", re.S))
red("an alert test only asserts silence", "ALERTS", lambda d: sub(d, TE, r"(alertname: JobsDeadRateHigh\n\s*exp_alerts:)\n(\s*- exp_labels.*?)(?=\n  - name:)", r"\1 []", re.S))
red("a firing entry with the wrong severity", "ALERTS", lambda d: sub(d, TE, r"(alertname: JobsOldestReadyAgeCritical\n\s*exp_alerts:\n\s*)- exp_labels: \{severity: page, queue: mail\}", r"\1- exp_labels: {severity: warning, queue: mail}"))
red("a firing entry with no exp_labels", "ALERTS", lambda d: sub(d, TE, r"(alertname: JobsOldestReadyAgeCritical\n\s*exp_alerts:\n\s*)- exp_labels: \{severity: page, queue: mail\}", r"\1- exp_annotations: {}"))
red("a firing entry with exp_labels null", "ALERTS", lambda d: sub(d, TE, r"(alertname: JobsOldestReadyAgeCritical\n\s*exp_alerts:\n\s*)- exp_labels: \{severity: page, queue: mail\}", r"\1- exp_labels: null"))
red("a firing entry with exp_labels ~", "ALERTS", lambda d: sub(d, TE, r"(alertname: JobsOldestReadyAgeCritical\n\s*exp_alerts:\n\s*)- exp_labels: \{severity: page, queue: mail\}", r"\1- exp_labels: ~"))
red("a firing entry for an alert with no rule", "ALERTS", lambda d: sub(d, TE, r"(alertname: JobsOldestReadyAgeCritical\n\s*exp_alerts:\n\s*)- exp_labels: \{severity: page, queue: mail\}", r"\1- exp_labels: {severity: page, queue: mail}\n      - eval_time: 1m\n        alertname: GhostAlert\n        exp_alerts:\n          - exp_labels: {severity: page}"))
red("an alert's runbook anchor is not a heading", "ALERTS", lambda d: edit(d, RU, "OPERATIONS.md#jobsdeadjobs", "OPERATIONS.md#nowhere"))
red("an alert reads a metric nobody emits", "ALERTS", lambda d: edit(d, RU, "jobs_dead_total[15m])) > 0", "jobs_zombie_total[15m])) > 0"))
red("an alert is removed", "ALERTS", lambda d: sub(d, RU, r"      - alert: JobsDeadRateHigh.*?(?=      - alert: JobsLeaseExpiryRate)", "", re.S))
red("a README password literal", "SECRETS", lambda d: wr(d, RD, rd(d, RD) + '\npassword = "correcthorse1"\n'))
red("the live lane sets the server password to a literal", "SECRETS", lambda d: wr(d, LV, rd(d, LV) + "\nexport POSTGRES_PASSWORD=abc\n"))
red("the live lane passes the server password in docker run -e", "SECRETS", lambda d: wr(d, LV, rd(d, LV) + "\ndocker run -d -e POSTGRES_PASSWORD=\"$pw\" x\n"))
red("the live lane passes a token in docker exec -e", "SECRETS", lambda d: wr(d, LV, rd(d, LV) + "\ndocker exec -e API_TOKEN=x c true\n"))


# ---- the properties themselves: can they fail? ---------------------------------------------------------------------------------
def _py(d):
    r = subprocess.run([sys.executable, "-I", "-B", os.path.join(d, PYTEST)], capture_output=True, text=True, env=ENV, cwd=d)
    return r.returncode, r.stdout + r.stderr


GOCACHE = []


def gocache():
    if not GOCACHE:   # one build cache for the whole run: the standard library is compiled once, not once per mutant
        GOCACHE.append(tempfile.mkdtemp(prefix="jobs-selftest-gocache-"))
    return GOCACHE[0]


CONTROL = {}


def _go(d):
    r = subprocess.run(["go", "test", "-count=1", "./..."], capture_output=True, text=True, env=dict(ENV, GOCACHE=gocache()), cwd=os.path.join(d, "jobs/go/core"))
    return r.returncode, r.stdout + r.stderr


def mutant(lang, name, rel, old, new):
    def run():
        d = fresh()
        try:
            run_ = _py if lang == "py" else _go
            if lang not in CONTROL:   # the control: the unmutated copy, run once per language, must be green
                CONTROL[lang] = run_(d)
            if CONTROL[lang][0] != 0:
                return "the control (unmutated) copy is red: %s" % CONTROL[lang][1][-200:]
            edit(d, rel, old, new)
            rc, out = run_(d)
            return None if rc != 0 else "the mutant SURVIVED: the %s properties stayed green" % lang
        except AssertionError as e:
            return str(e)
        finally:
            done(d)
    CASES.append(("MUTANT %s %s" % (lang, name), run, None if lang == "py" else have("go")))


P = "jobs/py/pgjobs/"
mutant("py", "backoff without a cap", P + "backoff.py", "            return cap_ms\n        d *= 2", "            return d\n        d *= 2")
mutant("py", "backoff delay can reach the ceiling", P + "backoff.py", "(c - half) * r_ppm // PPM", "(c - half) * (r_ppm + 1000) // PPM")
mutant("py", "backoff without the lower half", P + "backoff.py", "half = c // 2", "half = 0")
mutant("py", "backoff accepts attempt zero", P + "backoff.py", "if attempt < 1:", "if attempt < 0:")
mutant("py", "backoff ignores a random draw out of range", P + "backoff.py", "if not 0 <= r_ppm < PPM:", "if False:")
mutant("py", "done can be requeued", P + "state.py", '    ("dead", "ready"),', '    ("dead", "ready"),\n    ("done", "ready"),')
mutant("py", "a ready job can finish without running", P + "state.py", '    ("running", "done"),', '    ("ready", "done"),')
mutant("py", "unknown states are allowed in place", P + "state.py", "if old not in STATES or new not in STATES:\n        return False", "pass")
mutant("py", "a lease expires AT its deadline", P + "lease.py", "return now_ms > lease_until_ms", "return now_ms >= lease_until_ms")
mutant("py", "a heartbeat can shorten the lease", P + "lease.py", "return max(lease_until_ms, now_ms + lease_ms)", "return now_ms + lease_ms")
mutant("py", "the heartbeat interval is the whole lease", P + "lease.py", "return lease_ms // 3", "return lease_ms")
mutant("py", "an exhausted job is sent back to ready", P + "lease.py", 'return "dead" if attempts >= max_attempts else "ready"', 'return "ready"')
mutant("py", "a stale attempt may finish", P + "lease.py", "and job_attempt == attempt", "")
mutant("py", "a shared vector is edited", "jobs/vectors/backoff.json", '"want_ms": 2500', '"want_ms": 2501')
G = "jobs/go/core/"
mutant("go", "backoff without a cap", G + "backoff.go", "\t\t\treturn capMs, nil\n\t\t}\n\t\td *= 2", "\t\t\treturn d, nil\n\t\t}\n\t\td *= 2")
mutant("go", "backoff overflows past the cap", G + "backoff.go", "if d > capMs/2 {", "if d > capMs*4 {")
mutant("go", "done can be requeued", G + "state.go", '{"dead", "ready"}:    true,', '{"dead", "ready"}:    true,\n\t{"done", "ready"}: true,')
mutant("go", "a lease expires AT its deadline", G + "lease.go", "return nowMs > leaseUntilMs", "return nowMs >= leaseUntilMs")
mutant("go", "a heartbeat can shorten the lease", G + "lease.go", "return leaseUntilMs\n}", "return nowMs + leaseMs\n}")
mutant("go", "a stale attempt may finish", G + "lease.go", "&& jobAttempt == attempt", "")
mutant("go", "an exhausted job is sent back to ready", G + "lease.go", '\tif attempts >= maxAttempts {\n\t\treturn "dead"\n\t}\n', "")


# ---- the real suites ----------------------------------------------------------------------------------------------------------
def _real_py():
    rc, out = _py(MOD)
    m = re.search(r"Ran (\d+) tests", out)
    return None if rc == 0 and m and int(m.group(1)) == 14 else "python properties: rc=%s %s" % (rc, out[-200:])


def _real_go():
    r = subprocess.run(["go", "test", "-count=1", "-v", "./..."], capture_output=True, text=True, cwd=os.path.join(MOD, "jobs/go/core"), env=dict(ENV, GOCACHE=gocache()))
    n = len(re.findall(r"^    --- PASS", r.stdout, re.M))
    return None if r.returncode == 0 and n == 14 else "go properties: rc=%s pass=%d %s" % (r.returncode, n, r.stdout[-200:] + r.stderr[-200:])


def _promtool():
    ad = os.path.join(MOD, "jobs/observability/alerts")
    a = subprocess.run(["promtool", "check", "rules", "jobs.rules.yml"], capture_output=True, text=True, cwd=ad)
    b = subprocess.run(["promtool", "test", "rules", "jobs.rules.test.yml"], capture_output=True, text=True, cwd=ad)
    return None if a.returncode == 0 and b.returncode == 0 else "promtool: %s %s" % (a.stdout[-200:], b.stdout[-300:])


def _promtool_red():
    d = fresh()
    try:
        ad = os.path.join(d, "jobs/observability/alerts")
        edit(d, RU, "> 300\n        for: 10m", "> 3000\n        for: 10m")
        b = subprocess.run(["promtool", "test", "rules", "jobs.rules.test.yml"], capture_output=True, text=True, cwd=ad)
        return None if b.returncode != 0 else "the alert tests stayed green after the threshold moved: they test nothing"
    finally:
        done(d)


def _shellcheck():
    r = subprocess.run(["shellcheck", "-S", "warning", os.path.join(MOD, "scripts/jobs-live.sh"), os.path.join(MOD, "scripts/jobs-check.sh"),
                        os.path.join(MOD, "scripts/tests/jobs-selftest.sh")], capture_output=True, text=True)
    return None if r.returncode == 0 else "shellcheck: " + r.stdout[-300:]


def _vectors_valid():
    for n in ("backoff", "state", "lease"):
        json.loads(rd(MOD, "jobs/vectors/%s.json" % n))
    return None


def _sql_balanced():
    for rel in (S1, S2):
        t = chk.nocomment_sql(rd(MOD, rel))
        if t.count("$$") % 2 or t.count("(") != t.count(")"):
            return "%s: unbalanced $$ or parentheses" % rel
    return None


def _drivers_parse():
    for rel in ("jobs/py/pgjobs/enqueue.py", "jobs/py/pgjobs/worker.py", "jobs/py/tests/driver_live.py"):
        compile(rd(MOD, rel), rel, "exec")   # syntax only: psycopg is not in the hermetic image
    return None


add("the Python properties pass: 14 tests", _real_py)
add("the Go properties pass: 14 subtests", _real_go, have("go"))
add("promtool accepts the rules and every alert test passes", _promtool, have("promtool"))
add("promtool alert tests fail when a threshold moves (they test something)", _promtool_red, have("promtool"))
add("shellcheck -S warning is clean on the shell files", _shellcheck, have("shellcheck"))
add("the vectors are JSON", _vectors_valid)
add("the migrations have balanced $$ and parentheses", _sql_balanced)
add("the psycopg drivers are valid Python (syntax only)", _drivers_parse)


def _count_hook():
    env = {k: v for k, v in os.environ.items() if k != "SELFTEST_ONLY"}
    env["SELFTEST_COUNT_ONLY"] = "1"
    r = subprocess.run([sys.executable, "-I", "-B", os.path.join(HERE, "jobs_selftest.py")], capture_output=True, text=True, env=env)
    m = re.match(r"would run: (\d+) ok, (\d+) skipped$", (r.stdout.strip().splitlines() or [""])[-1])
    if not m:
        return "the hook printed %r" % r.stdout[-100:]
    runnable = [c for c in CASES if c[2] is None or c[2]()]
    if int(m.group(1)) != len(runnable) or int(m.group(2)) != len(CASES) - len(runnable):
        return "the hook says %s ok / %s skipped, this run registered %d runnable / %d skipped" % (m.group(1), m.group(2), len(runnable), len(CASES) - len(runnable))
    return None


add("the count hook equals this run", _count_hook)


def main():
    only = os.environ.get("SELFTEST_ONLY", "")
    cases = [(n, f, pre) for n, f, pre in CASES if not only or re.search(only, n)]
    runnable = [c for c in cases if c[2] is None or c[2]()]
    skipped = len(cases) - len(runnable)
    if os.environ.get("SELFTEST_COUNT_ONLY") == "1":
        print("would run: %d ok, %d skipped" % (len(runnable), skipped))
        return 0
    if only and not cases:
        print("FAIL harness: SELFTEST_ONLY=%r matched no case" % only)
        print("0 ok, 1 failed, 0 skipped")
        return 1
    ok = bad = 0
    for name, fn, pre in cases:
        if pre is not None and not pre():
            print("SKIP %s" % name)
            continue
        try:
            why = fn()
        except Exception as e:  # a crash inside a case is that case's failure, never the run's
            why = "%s: %s" % (type(e).__name__, e)
        if why is None:
            ok += 1
            print("ok   %s" % name)
        else:
            bad += 1
            print("FAIL %s: %s" % (name, why))
    print("%d ok, %d failed, %d skipped" % (ok, bad, skipped))
    return 1 if bad else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    finally:
        for g in GOCACHE:
            shutil.rmtree(g, ignore_errors=True)
