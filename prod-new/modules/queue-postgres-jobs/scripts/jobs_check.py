"""jobs_check.py -- the static check of the queue-postgres-jobs module. Every rule prints `FAIL <RULE>: <message>`; the last line is
`jobs-check: FAIL <N>`. Exit 0 clean, 1 a rule failed, 2 usage. Reads files only: no network, no database, no docker.

Rules (each is mutated in scripts/tests/jobs_selftest.py):
  LAYOUT          the module's files exist and nothing else is placed outside jobs/, scripts/ and module.json
  MIGRATIONS      NNNN_snake_case.sql, contiguous from 0001, no DROP / TRUNCATE
  SCHEMA-COLUMNS  jobs.job has the columns the protocol needs, payload is jsonb
  SCHEMA-STATE    the state CHECK is exactly ready/running/done/dead; the lease and finish-time constraints exist
  SCHEMA-GUARD    the transition trigger exists and the SQL, Python and Go transition tables are the same five pairs
  INDEX-CLAIM     the partial index on ready jobs serves the claim's order; the lease, unique-key and retention indexes exist
  CLAIM           claim uses FOR UPDATE SKIP LOCKED, run_at <= now(), the documented order, and counts the attempt at claim
  FENCING         complete / fail / heartbeat accept only state running, the same owner and the same attempt
  RETRY-BOUNDED   no unbounded retry: max_attempts has a finite CHECK, attempts is bounded, reset only by requeue, no retry loop in a worker
  ONE-SQL         the Go and Python drivers hold no table SQL and call only functions the migration defines
  PURE            the pure logic and the hermetic tests import no driver, network, process or clock
  PROPERTIES      the same property names, in the table, in the Python tests and in the Go tests
  PIN             the live lane takes the Postgres image from db/image.lock by digest, never :latest, never pulls without the disk guard
  LIVE-LANE       the live lane has its watchdog, cleanup by id, a run-time password and every required case
  DOCS            the docs have their sections, the exact guarantee, the reversal triggers with numbers, every alert's runbook anchor
  ALERTS          each alert has a promtool test, a runbook anchor in OPERATIONS.md, and reads a metric required-metrics.txt lists
  DRIVER-PINS     the drivers' dependencies are pinned and verified: exact pgx version in go.mod with go.sum lines for every required module, exact
                  psycopg versions with sha256 hashes in requirements.txt, and the lane installs offline with the hashes required
  DRIVER-LANE     the pgx and the psycopg driver run the same driver-* cases (same names), each against the pinned server
  SECRETS         no password or token literal
"""
import json
import os
import re
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
MOD = os.path.dirname(HERE)

FILES = [
    "module.json", "jobs/README.md", "jobs/OPERATIONS.md", "jobs/properties.tsv",
    "jobs/migrations/0001_jobs_schema.sql", "jobs/migrations/0002_jobs_functions.sql",
    "jobs/vectors/backoff.json", "jobs/vectors/state.json", "jobs/vectors/lease.json",
    "jobs/py/pgjobs/__init__.py", "jobs/py/pgjobs/backoff.py", "jobs/py/pgjobs/state.py", "jobs/py/pgjobs/lease.py",
    "jobs/py/pgjobs/enqueue.py", "jobs/py/pgjobs/worker.py", "jobs/py/tests/test_properties.py",
    "jobs/go/core/go.mod", "jobs/go/core/backoff.go", "jobs/go/core/state.go", "jobs/go/core/lease.go", "jobs/go/core/properties_test.go",
    "jobs/go/pgx/go.mod", "jobs/go/pgx/go.sum", "jobs/go/pgx/enqueue.go", "jobs/go/pgx/worker.go", "jobs/go/pgx/driver_live_test.go",
    "jobs/py/requirements.txt", "jobs/py/tests/driver_live.py", "scripts/jobs-drivers-fetch.sh",
    "jobs/observability/alerts/jobs.rules.yml", "jobs/observability/alerts/jobs.rules.test.yml", "jobs/observability/required-metrics.txt",
    "scripts/jobs-check.sh", "scripts/jobs_check.py", "scripts/jobs-live.sh", "scripts/tests/jobs-selftest.sh", "scripts/tests/jobs_selftest.py",
]
STATES = ("ready", "running", "done", "dead")
COLUMNS = {"id": "bigint", "queue": "text", "kind": "text", "payload": "jsonb", "state": "text", "priority": "smallint", "attempts": "integer",
           "max_attempts": "integer", "run_at": "timestamptz", "lease_owner": "text", "lease_until": "timestamptz", "unique_key": "text",
           "last_error": "text", "created_at": "timestamptz", "updated_at": "timestamptz", "finished_at": "timestamptz"}
FUNCS = ("enqueue", "claim", "heartbeat", "complete", "fail", "reap", "requeue", "purge")
ALERTS = ("JobsOldestReadyAgeHigh", "JobsOldestReadyAgeCritical", "JobsDeadJobs", "JobsDeadRateHigh", "JobsLeaseExpiryRate", "JobsMetricsAbsent")
LIVE_CASES = ("migrations-apply", "concurrent-claims-recorded-once", "not-redelivered-before-lease-expiry", "redelivered-on-attempt-2",
              "late-complete-of-dead-attempt-refused", "stale-attempt-of-the-same-owner-refused", "enqueue-rolled-back-leaves-no-job", "third-failure-is-dead", "unique-key-refuses-duplicate",
              "scheduled-not-claimed-early", "claim-plan-uses-partial-index", "claim-function-scans-job-claim-idx", "done-to-ready-refused",
              "purge-deletes-in-batches", "notify-delivered-only-after-commit")
README_SECTIONS = ("When to use it, and when to move to a broker", "The delivery guarantee", "What the live lane proves")
OPS_SECTIONS = ("Lease and heartbeat sizing", "What happens on a worker crash", "Retries, poison jobs and the dead state", "Ordering",
                "LISTEN/NOTIFY is a hint", "Bloat and vacuum")


class Root:
    def __init__(self, root):
        self.root = root

    def has(self, rel):
        return os.path.isfile(os.path.join(self.root, rel))

    def read(self, rel):
        try:
            with open(os.path.join(self.root, rel), encoding="utf-8") as f:
                return f.read()
        except OSError:
            return ""


def norm(s):
    return re.sub(r"\s+", " ", s).strip().lower()


def nocomment_sql(s):
    return re.sub(r"--[^\n]*", "", s)


def functions(sql):
    """name -> normalized body of every `CREATE FUNCTION jobs.<name>(...) ... AS $$ body $$`."""
    out = {}
    for m in re.finditer(r"create\s+function\s+jobs\.(\w+)\s*\(.*?\bas\s*\$\$(.*?)\$\$", nocomment_sql(sql), re.S | re.I):
        out[m.group(1)] = norm(m.group(2))
    return out


def sql_all(r):
    return "\n".join(r.read(f) for f in ("jobs/migrations/0001_jobs_schema.sql", "jobs/migrations/0002_jobs_functions.sql"))


def table_body(sql):
    m = re.search(r"create\s+table\s+jobs\.job\s*\((.*?)\n\)\s*(?:--[^\n]*\n)*\s*with\b", nocomment_sql(sql), re.S | re.I) or \
        re.search(r"create\s+table\s+jobs\.job\s*\((.*?)\n\)", nocomment_sql(sql), re.S | re.I)
    return m.group(1) if m else ""


def slug(h):
    return re.sub(r"[^a-z0-9 _-]", "", h.lower()).replace(" ", "-")


def headings(md):
    return [m.group(2).strip() for m in re.finditer(r"^(#{1,6})\s+(.*)$", md, re.M)]


def rule_layout(r, out):
    for f in FILES:
        if not r.has(f):
            out.append("LAYOUT: missing %s" % f)
    for dp, dn, fn in os.walk(r.root):
        dn[:] = [d for d in dn if d != ".git"]
        for f in fn:
            rel = os.path.relpath(os.path.join(dp, f), r.root)
            if rel != "module.json" and not rel.startswith(("jobs/", "scripts/")):
                out.append("LAYOUT: %s is outside jobs/, scripts/ and module.json (a module places only those)" % rel)
            if "__pycache__" in rel or rel.endswith(".pyc"):
                out.append("LAYOUT: %s is bytecode" % rel)
    try:
        mj = json.loads(r.read("module.json"))
        if mj.get("id") != "queue-postgres-jobs" or mj.get("unit_kind") != "none" or mj.get("placement") != {"jobs/**": "root", "scripts/**": "root"}:
            out.append("LAYOUT: module.json must be id queue-postgres-jobs, unit_kind none, placement jobs/** and scripts/** at root")
    except ValueError:
        out.append("LAYOUT: module.json is not JSON")


def rule_migrations(r, out):
    d = os.path.join(r.root, "jobs/migrations")
    names = sorted(os.listdir(d)) if os.path.isdir(d) else []
    for i, n in enumerate(names, 1):
        m = re.match(r"^([0-9]{4})_[a-z0-9_]+\.sql$", n)
        if not m:
            out.append("MIGRATIONS: %s is not NNNN_snake_case.sql" % n)
        elif int(m.group(1)) != i:
            out.append("MIGRATIONS: %s breaks the sequence (expected %04d)" % (n, i))
        sql = nocomment_sql(r.read("jobs/migrations/" + n))
        for bad in re.findall(r"\b(drop\s+\w+|truncate)\b", sql, re.I):
            out.append("MIGRATIONS: %s contains `%s`: a queue migration never destroys" % (n, bad))
    if not names:
        out.append("MIGRATIONS: no migration")


def rule_schema(r, out):
    sql = sql_all(r)
    body = table_body(sql)
    for col, typ in COLUMNS.items():
        if not re.search(r"^\s*%s\s+%s\b" % (col, typ), body, re.M | re.I):
            out.append("SCHEMA-COLUMNS: jobs.job has no column `%s %s`" % (col, typ))
    n = norm(body)
    m = re.search(r"state text not null default 'ready' check \(state in \(([^)]*)\)\)", n)
    got = tuple(re.findall(r"'(\w+)'", m.group(1))) if m else ()
    if got != STATES:
        out.append("SCHEMA-STATE: the state CHECK must list exactly %s, got %s" % (STATES, got))
    for name in ("job_lease_iff_running", "job_finished_iff_terminal", "job_attempts_bounded"):
        if "constraint %s check" % name not in n:
            out.append("SCHEMA-STATE: constraint %s is missing" % name)
    if not re.search(r"state = 'running' and lease_owner is not null and lease_until is not null", n):
        out.append("SCHEMA-STATE: a running job must have an owner and a lease")
    # the guard: trigger + the three tables are one table
    trig = re.search(r"create\s+trigger\s+\w+\s+before\s+update\s+of\s+state\s+on\s+jobs\.job\s+for\s+each\s+row\s+execute\s+function\s+jobs\.guard_transition", sql, re.I)
    if not trig:
        out.append("SCHEMA-GUARD: no BEFORE UPDATE OF state trigger calling jobs.guard_transition on jobs.job")
    g = functions(r.read("jobs/migrations/0001_jobs_schema.sql")).get("guard_transition", "")
    sqlset = set(re.findall(r"\('(\w+)', '(\w+)'\)", g))
    if "new.state = old.state then return new" not in g:
        out.append("SCHEMA-GUARD: guard_transition must let a same-state update through (heartbeats)")
    py = re.search(r"TRANSITIONS = frozenset\(\{(.*?)\}\)", r.read("jobs/py/pgjobs/state.py"), re.S)
    pyset = set(re.findall(r'\("(\w+)", "(\w+)"\)', py.group(1))) if py else set()
    goset = set(re.findall(r'\{"(\w+)", "(\w+)"\}:\s*true', r.read("jobs/go/core/state.go")))
    if not (sqlset == pyset == goset and len(sqlset) == 5):
        out.append("SCHEMA-GUARD: the transition tables differ or are not five pairs: sql=%s py=%s go=%s" % (sorted(sqlset), sorted(pyset), sorted(goset)))
    ns = norm(nocomment_sql(r.read("jobs/migrations/0001_jobs_schema.sql")))
    want = "create index job_claim_idx on jobs.job (queue, priority desc, run_at, id) where state = 'ready'"
    if want not in ns:
        out.append("INDEX-CLAIM: job_claim_idx must be `%s`" % want)
    for frag, what in (("create index job_lease_idx on jobs.job (lease_until) where state = 'running'", "lease index"),
                       ("create unique index job_unique_key_idx on jobs.job (queue, unique_key) where unique_key is not null and state in ('ready', 'running')", "unique-key index"),
                       ("create index job_finished_idx on jobs.job (state, finished_at) where state in ('done', 'dead')", "retention index")):
        if frag not in ns:
            out.append("INDEX-CLAIM: the %s is missing or not partial as documented (`%s`)" % (what, frag))
    if "fillfactor = 70" not in ns or "autovacuum_vacuum_threshold" not in ns:
        out.append("INDEX-CLAIM: the hot table lost its fillfactor / per-table autovacuum settings")


def rule_functions(r, out):
    fn = functions(r.read("jobs/migrations/0002_jobs_functions.sql"))
    for f in FUNCS:
        if f not in fn:
            out.append("CLAIM: jobs.%s is not defined" % f)
    c = fn.get("claim", "")
    for frag in ("for update skip locked", "run_at <= now()", "state = 'ready'", "order by priority desc, run_at, id", "attempts = j.attempts + 1",
                 "state = 'running'", "lease_until = now() + p_lease"):
        if frag not in c:
            out.append("CLAIM: jobs.claim lost `%s`" % frag)
    for f in ("reap", "purge"):
        if "for update skip locked" not in fn.get(f, ""):
            out.append("CLAIM: jobs.%s must lock with FOR UPDATE SKIP LOCKED (concurrent reapers and purgers must not wait)" % f)
    for f in ("complete", "fail", "heartbeat"):
        b = fn.get(f, "")
        for frag in ("state = 'running'", "lease_owner = p_owner", "attempts = p_attempt"):
            if frag not in b:
                out.append("FENCING: jobs.%s lost `%s`" % (f, frag))
    if "lease_until < now()" not in fn.get("reap", "") or "'dead' else 'ready'" not in fn.get("reap", ""):
        out.append("CLAIM: jobs.reap must test lease_until < now() and send exhausted jobs to dead, the rest to ready")
    if "greatest(lease_until" not in fn.get("heartbeat", ""):
        out.append("FENCING: jobs.heartbeat must never shorten a lease (greatest)")
    if "attempts >= max_attempts" not in fn.get("fail", ""):
        out.append("RETRY-BOUNDED: jobs.fail must send a job with no attempts left to dead")
    if "unique_key" not in fn.get("enqueue", "") or "on conflict (queue, unique_key) where unique_key is not null and state in ('ready', 'running') do nothing" not in fn.get("enqueue", ""):
        out.append("CLAIM: jobs.enqueue must refuse a duplicate active unique_key with ON CONFLICT ... DO NOTHING")
    # RETRY-BOUNDED
    sql = norm(nocomment_sql(r.read("jobs/migrations/0001_jobs_schema.sql")))
    m = re.search(r"max_attempts integer not null default \d+ check \(max_attempts between (\d+) and (\d+)\)", sql)
    if not m or int(m.group(1)) < 1 or int(m.group(2)) > 100:
        out.append("RETRY-BOUNDED: max_attempts must be CHECK BETWEEN 1 AND <=100")
    allsql = norm(nocomment_sql(sql_all(r)))
    if "infinity" in allsql or "max_attempts integer null" in allsql:
        out.append("RETRY-BOUNDED: an unbounded attempt count is not allowed")
    for name, body in fn.items():
        if name != "requeue" and re.search(r"attempts = 0\b", body):
            out.append("RETRY-BOUNDED: jobs.%s resets attempts; only the operator's jobs.requeue may" % name)
    for f in ("jobs/py/pgjobs/worker.py", "jobs/go/pgx/worker.go"):
        t = r.read(f)
        if re.search(r"while\s+True|for\s*\{|for\s+true\b", t):
            out.append("RETRY-BOUNDED: %s retries in an open loop; a failed job goes back to the table with a backoff, the table bounds it" % f)
    for f, pat in (("jobs/py/pgjobs/backoff.py", r"CAP_MS\s*=\s*\d"), ("jobs/go/core/backoff.go", r"CapMs\s+int64\s*=\s*\d")):
        if not re.search(pat, r.read(f)):
            out.append("RETRY-BOUNDED: %s has no cap on the delay" % f)
    if "1 <= max_attempts <= 50" not in r.read("jobs/py/pgjobs/enqueue.py") or "o.MaxAttempts > 50" not in r.read("jobs/go/pgx/enqueue.go"):
        out.append("RETRY-BOUNDED: a driver's enqueue must refuse max_attempts outside 1..50")


def rule_drivers(r, out):
    defined = set(functions(r.read("jobs/migrations/0002_jobs_functions.sql")))
    drivers = ("jobs/py/pgjobs/enqueue.py", "jobs/py/pgjobs/worker.py", "jobs/go/pgx/enqueue.go", "jobs/go/pgx/worker.go")
    for f in drivers:
        t = r.read(f)
        if re.search(r"\b(insert\s+into|update|delete\s+from)\s+jobs\.job\b", t, re.I):
            out.append("ONE-SQL: %s holds table SQL; the protocol lives in the jobs.* functions" % f)
        for name in re.findall(r"jobs\.(\w+)\(", t):
            if name not in defined:
                out.append("ONE-SQL: %s calls jobs.%s, which the migration does not define" % (f, name))
    used = set()
    for f in drivers:
        used |= set(re.findall(r"jobs\.(\w+)\(", r.read(f)))
    for need in ("enqueue", "claim", "heartbeat", "complete", "fail", "reap"):
        if need not in used:
            out.append("ONE-SQL: no driver calls jobs.%s" % need)
    w = r.read("jobs/py/pgjobs/worker.py")
    if "POLL_S" not in w or "LISTEN jobs" not in w or "pollEvery" not in r.read("jobs/go/pgx/worker.go"):
        out.append("ONE-SQL: a worker that LISTENs must also poll (NOTIFY is a hint, never the source of truth)")
    # PURE
    allowed_py = {"enqueue.py": None}
    for f in ("backoff", "state", "lease"):
        t = r.read("jobs/py/pgjobs/%s.py" % f)
        for imp in re.findall(r"^\s*(?:import|from)\s+(\w+)", t, re.M):
            out.append("PURE: jobs/py/pgjobs/%s.py imports %s; the pure logic imports nothing" % (f, imp))
    for f in ("backoff", "state", "lease"):
        t = r.read("jobs/go/core/%s.go" % f)
        for imp in re.findall(r'^\s*(?:import\s+)?"([\w/.]+)"', t, re.M):
            if imp not in ("errors", "fmt"):
                out.append("PURE: jobs/go/core/%s.go imports %s; only errors and fmt are allowed" % (f, imp))
        if re.search(r"\btime\.|\bmath/rand|\bos\.", t):
            out.append("PURE: jobs/go/core/%s.go reads a clock, a random source or the environment" % f)
    for f in ("jobs/py/tests/test_properties.py",):
        for imp in re.findall(r"^(?:import|from)\s+(\w+)", r.read(f), re.M):
            if imp not in ("json", "os", "sys", "unittest", "pgjobs"):
                out.append("PURE: %s imports %s; a hermetic test imports no driver, network or process module" % (f, imp))
    for imp in re.findall(r'^\s*"([\w/.]+)"', r.read("jobs/go/core/properties_test.go"), re.M):
        if imp not in ("encoding/json", "os", "testing"):
            out.append("PURE: jobs/go/core/properties_test.go imports %s" % imp)
    if re.search(r"\btime\.sleep|\bsleep\(|time\.Sleep|docker|psycopg|pgx", r.read("jobs/py/tests/test_properties.py") + r.read("jobs/go/core/properties_test.go"), re.I):
        out.append("PURE: a hermetic test sleeps or names a driver or docker")


def rule_properties(r, out):
    names = []
    for line in r.read("jobs/properties.tsv").splitlines():
        if line.strip() and not line.startswith("#"):
            names.append(line.split("\t")[0])
    if len(names) != len(set(names)) or not names:
        out.append("PROPERTIES: jobs/properties.tsv is empty or has a duplicate name")
    py = set(re.findall(r"^    def test_(\w+)\(", r.read("jobs/py/tests/test_properties.py"), re.M))
    go = set(re.findall(r't\.Run\("(\w+)"', r.read("jobs/go/core/properties_test.go")))
    for n in names:
        if n not in py:
            out.append("PROPERTIES: %s has no Python test" % n)
        if n not in go:
            out.append("PROPERTIES: %s has no Go test" % n)
    for n in sorted((py | go) - set(names)):
        out.append("PROPERTIES: test %s is not in jobs/properties.tsv (the two languages prove the same names)" % n)
    for g in ("backoff", "state", "lease"):
        if not any(n.startswith(g + "_") for n in names):
            out.append("PROPERTIES: no %s property" % g)


def rule_live(r, out):
    s = r.read("scripts/jobs-live.sh")
    for frag, why in (("image.lock", "reads the pinned image from db/image.lock"), ('"postgres@$digest"', "runs the image by digest"),
                      ("--cpus 2 --network none --name", "limits the server container to 2 CPUs and no network"), ("df -g", "guards the pull on free disk"), ("-ge 90", "needs 90 GB free to pull"),
                      ('docker rm -f -v "$cid"', "removes only its container, by id"), ("trap cleanup EXIT", "cleans up on exit"),
                      ("sleep 115;", "has a watchdog under 2 minutes"), ("od -An -N16", "makes its password at run time"),
                      ("jobs-live: $f FAIL", "ends with its FAIL count")):
        if frag not in s:
            out.append("LIVE-LANE: scripts/jobs-live.sh no longer %s (`%s`)" % (why, frag))
    for c in LIVE_CASES:
        if not re.search(r'\beq %s\b' % re.escape(c), s):
            out.append("LIVE-LANE: the live lane has no case `%s`" % c)
    # PIN
    for f in ("scripts/jobs-live.sh", "jobs/README.md", "jobs/OPERATIONS.md"):
        t = r.read(f)
        if re.search(r"(?<![\w.-])(postgres|timescale/timescaledb):[\w.-]+(?!@)(?![\w.@-])", t) or ":latest" in t:
            out.append("PIN: %s names an image by tag without a digest, or :latest" % f)
    for line in s.splitlines():
        if re.search(r"docker\s+(system|image|container|volume)\s+prune|docker\s+rm\s+\$\(|docker\s+rmi\s+-f\s+\$\(", line):
            out.append("PIN: jobs-live.sh removes by pattern (`%s`); only by id or digest" % line.strip())
    if re.search(r"\bdocker\s+pull\b", s) and s.find("df -g") > s.find("docker pull"):
        out.append("PIN: the disk guard must come before docker pull")
    if re.search(r"^\s*(?!#)(?![^\n]*drun\(\))[^\n]*docker\s+run\b(?![^\n]*postgres@)", s.replace("\\\n", " "), re.M):
        out.append("PIN: a docker run in the live lane does not use postgres@$digest")


def rule_docs(r, out):
    rd, ops = r.read("jobs/README.md"), r.read("jobs/OPERATIONS.md")
    hr = [h for h in headings(rd)]
    ho = [h for h in headings(ops)]
    for s in README_SECTIONS:
        if not any(h == s or h.startswith(s + " (") for h in hr):
            out.append("DOCS: README.md has no section `%s`" % s)
    for s in OPS_SECTIONS:
        if s not in ho:
            out.append("DOCS: OPERATIONS.md has no section `%s`" % s)
    low = rd.lower()
    for frag in ("at-least-once", "exactly-once is not offered", "idempotent", "transactional enqueue"):
        if frag not in low:
            out.append("DOCS: README.md does not state `%s`" % frag)
    for frag in ("broker-kafka", "broker-sqs", "reversal triggers"):
        if frag not in low:
            out.append("DOCS: README.md has no reversal trigger naming `%s`" % frag)
    trig = rd.split("## The delivery guarantee")[0]
    if len(re.findall(r"\*\*(?:above )?\d[\d ]*(?: jobs/s| worker processes| dead tuples)?\*\*|above \*\*\d", trig)) < 3:
        out.append("DOCS: the reversal triggers carry no numbers")
    for frag in ("not guaranteed", "one worker", "fencing token", "pg_repack", "partition by `created_at`", "poll every 5 s"):
        if frag not in ops.lower() and frag not in ops:
            out.append("DOCS: OPERATIONS.md lost `%s`" % frag)


def rule_alerts(r, out):
    rules = r.read("jobs/observability/alerts/jobs.rules.yml")
    tests = r.read("jobs/observability/alerts/jobs.rules.test.yml")
    metrics = r.read("jobs/observability/required-metrics.txt")
    names = re.findall(r"- alert: (\w+)", rules)
    if set(names) != set(ALERTS):
        out.append("ALERTS: the alert set is %s, want %s" % (sorted(names), sorted(ALERTS)))
    anchors = {slug(h) for h in headings(r.read("jobs/OPERATIONS.md"))}
    for n in names:
        if not re.search(r"alertname:\s*%s\b" % n, tests):
            out.append("ALERTS: %s has no promtool test" % n)
        if not re.search(r"alertname:\s*%s\b[^\n]*\n\s*exp_alerts:\n\s*- exp_labels" % n, tests):
            out.append("ALERTS: %s has no test where it FIRES (only the quiet case)" % n)
        sev = re.search(r"- alert: %s\b.*?labels:\s*\{[^}]*\bseverity:\s*(\w+)" % n, rules, re.S)
        for body in re.findall(r"alertname:\s*%s\b[^\n]*\n\s*exp_alerts:([^\n]*(?:\n(?!\s*- eval_time|\s*- name:)[^\n]*)*)" % n, tests):
            for ent in re.split(r"\n\s*- (?=exp_)", body)[1:]:   # one entry per firing alert; key order inside exp_labels does not matter
                lab = re.match(r"exp_labels:\s*(\{[^}]*\}|(?:\n\s+\w+:[^\n]*)+)", ent)
                if not sev or not lab or not re.search(r"(?:[{,\s])severity:\s*%s\s*(?:[,}\n]|$)" % sev.group(1), lab.group(1)):
                    out.append("ALERTS: a firing exp_alerts entry of %s has no exp_labels severity equal to the rule's (%s)" % (n, sev.group(1) if sev else "?"))
    for an_, body in re.findall(r"alertname:\s*(\w+)\b[^\n]*\n\s*exp_alerts:([^\n]*(?:\n(?!\s*- eval_time|\s*- name:)[^\n]*)*)", tests):
        if an_ not in names:   # a firing entry naming an alert with no rule: its own finding, never a severity one
            for ent in re.split(r"\n\s*- (?=exp_)", body)[1:]:
                out.append("ALERTS: exp_alerts names an alert with no rule: %s" % an_)
    for m in re.finditer(r"runbook: \"jobs/OPERATIONS\.md#(\w+)\"", rules):
        if m.group(1) not in anchors:
            out.append("ALERTS: runbook anchor #%s is not a heading of OPERATIONS.md" % m.group(1))
    if len(re.findall(r"runbook:", rules)) != len(names):
        out.append("ALERTS: an alert has no runbook annotation")
    for m in set(re.findall(r"\b(jobs_\w+?)(?:\[|\)|\s|$)", "\n".join(l for l in rules.splitlines() if "expr:" in l))):
        if not re.search(r"^%s\t" % re.escape(m), metrics, re.M):
            out.append("ALERTS: the rules read %s, which required-metrics.txt does not list" % m)
    if not re.search(r"JobsOldestReadyAge\w+", rules) or not re.search(r"jobs_dead_total", rules) or not re.search(r"jobs_lease_expired_total", rules):
        out.append("ALERTS: queue age, dead rate and lease expiry rate must each be alerted")


def rule_secrets(r, out):
    for f in FILES:
        t = r.read(f)
        if f == "scripts/jobs_check.py" or f == "scripts/tests/jobs_selftest.py":
            continue
        for m in re.finditer(r"(?i)(password|passwd|secret|token|api[_-]?key)\s*[:=]\s*['\"]?([A-Za-z0-9+/_-]{8,})", t):
            if not m.group(2).startswith(("pw", "$")) and not re.match(r"^[a-z_]+$", m.group(2)):
                out.append("SECRETS: %s has a secret-shaped literal near `%s`" % (f, m.group(1)))
        if re.search(r"POSTGRES_PASSWORD=[^\"$\s]", t):
            out.append("SECRETS: %s sets POSTGRES_PASSWORD to a literal" % f)
        # a secret on a docker -e flag shows in the host's `ps` and in `docker inspect`; an interpolated one too (`-e POSTGRES_PASSWORD="$pw"`)
        for ln in t.splitlines():
            if re.search(r"\bdocker\s+(?:exec|run)\b[^|;&\n]*\s-e\s+(?!\w*_FILE=)\w*(?:PASSWORD|PASSWD|PWD|SECRET|TOKEN)\w*=", ln) or re.search(r"\b(?:psql|pg_dump|pg_restore|createdb)\b[^|;&\n]*\s--password\b", ln):
                out.append("SECRETS: %s puts a secret on a docker -e flag or a client argv (%s)" % (f, ln.strip()[:50]))


def rule_driver_pins(r, out):
    gm, gs, rq = r.read("jobs/go/pgx/go.mod"), r.read("jobs/go/pgx/go.sum"), r.read("jobs/py/requirements.txt")
    reqs = re.findall(r"^\s*([\w./-]+)\s+(v[\w.+-]+)(?:\s+//\s*indirect)?\s*$", "\n".join(re.findall(r"(?s)require \((.*?)\)", gm)), re.M)
    reqs += re.findall(r"^require\s+([\w./-]+)\s+(v[\w.+-]+)\s*$", gm, re.M)
    mods = {m: v for m, v in reqs if m != "pgjobs/core"}
    pgx = mods.get("github.com/jackc/pgx/v5", "")
    if not re.fullmatch(r"v\d+\.\d+\.\d+", pgx):
        out.append("DRIVER-PINS: go.mod must require github.com/jackc/pgx/v5 at an exact release (vX.Y.Z), got %r" % pgx)
    if "replace pgjobs/core => ../core" not in gm:
        out.append("DRIVER-PINS: go.mod lost the replace of pgjobs/core")
    for m, v in sorted(mods.items()):
        for suffix in ("", "/go.mod"):
            if not re.search(r"^%s %s%s h1:[A-Za-z0-9+/]{43}=$" % (re.escape(m), re.escape(v), re.escape(suffix)), gs, re.M):
                out.append("DRIVER-PINS: go.sum has no verified hash for %s %s%s" % (m, v, suffix))
    names = set()
    lines = [l for l in re.sub(r"\\\n", " ", rq).splitlines() if l.strip() and not l.lstrip().startswith("#")]
    for l in lines:
        m = re.match(r"^([A-Za-z0-9_.-]+)==(\d+\.\d+(?:\.\d+)*)((?:\s+--hash=sha256:[0-9a-f]{64})+)\s*$", l.strip())
        if not m:
            out.append("DRIVER-PINS: requirements.txt line is not `name==exact-version` with at least one --hash=sha256:<64 hex>: %r" % l.strip()[:80])
        else:
            names.add(m.group(1))
    for need in ("psycopg", "psycopg-binary"):
        if need not in names:
            out.append("DRIVER-PINS: requirements.txt does not pin %s" % need)
    live, fetch = [("\n".join(l for l in r.read(f).splitlines() if not l.lstrip().startswith("#"))) for f in ("scripts/jobs-live.sh", "scripts/jobs-drivers-fetch.sh")]   # code, not comments
    for frag, what in (("--require-hashes", "installs the wheels with hashes required"), ("--no-index", "installs offline"), ("GOPROXY=off", "builds Go with the proxy off"),
                       ('--network "container:$cid"', "gives the driver containers only the server's loopback"), ("JOBS_DRIVER_IMAGE", "takes the driver image from JOBS_DRIVER_IMAGE"),
                       ("sha256:[0-9a-f]{64}", "accepts only a digest or image id")):
        if frag not in live:
            out.append("DRIVER-PINS: the live lane no longer %s (`%s`)" % (what, frag))
    for frag, what in (("--require-hashes", "downloads the wheels with hashes required"), ("go mod download", "downloads the Go modules (verified by go.sum)"),
                       ("sha256:[0-9a-f]{64}", "accepts only a digest or image id")):
        if frag not in fetch:
            out.append("DRIVER-PINS: jobs-drivers-fetch.sh no longer %s (`%s`)" % (what, frag))
    if re.search(r"(?i)\blatest\b", live + fetch + rq + gm):
        out.append("DRIVER-PINS: `latest` appears in the driver lane, the fetch step or a pin file")


def rule_driver_lane(r, out):
    go = set(re.findall(r'eq\("(driver-[\w-]+)"', r.read("jobs/go/pgx/driver_live_test.go")))
    py = set(re.findall(r'eq\("(driver-[\w-]+)"', r.read("jobs/py/tests/driver_live.py")))
    for n in sorted(go - py):
        out.append("DRIVER-LANE: case %s is only in the Go driver lane" % n)
    for n in sorted(py - go):
        out.append("DRIVER-LANE: case %s is only in the Python driver lane" % n)
    for n in ("driver-enqueue-rolled-back-leaves-no-job", "driver-concurrent-claims-exactly-once", "driver-killed-job-redelivered-after-lease",
              "driver-stale-attempt-complete-refused", "driver-max-attempts-dead", "driver-unique-key-refuses-duplicate"):
        if n not in go or n not in py:
            out.append("DRIVER-LANE: the required case %s is missing from a driver" % n)
    live = r.read("scripts/jobs-live.sh")
    for frag in ("go build ./...", "go vet -tags live", "-tags live", "compileall", "driver_live.py", "--drivers"):
        if frag not in live:
            out.append("DRIVER-LANE: the live lane does not run `%s`" % frag)
    if "//go:build live" not in r.read("jobs/go/pgx/driver_live_test.go"):
        out.append("DRIVER-LANE: the Go lane test must be behind the `live` build tag (it needs a server)")
    if not re.search(r"os\.kill|proc\.kill|Process\.Kill", r.read("jobs/py/tests/driver_live.py") + r.read("jobs/go/pgx/driver_live_test.go"), re.I):
        out.append("DRIVER-LANE: no driver case kills a worker process")


RULES = [("LAYOUT", rule_layout), ("MIGRATIONS", rule_migrations), ("SCHEMA", rule_schema), ("CLAIM", rule_functions), ("ONE-SQL", rule_drivers),
         ("PROPERTIES", rule_properties), ("LIVE-LANE", rule_live), ("DRIVER-PINS", rule_driver_pins), ("DRIVER-LANE", rule_driver_lane), ("DOCS", rule_docs), ("ALERTS", rule_alerts), ("SECRETS", rule_secrets)]


def run(root, only=None):
    r, found = Root(root), []
    for name, fn in RULES:
        fn(r, found)
    if only:
        found = [f for f in found if f.startswith(only + ":") or f.startswith(only + "-")]
    return found


def main(argv):
    root, only, i = MOD, None, 0
    while i < len(argv):
        if argv[i] == "--root" and i + 1 < len(argv):
            root, i = argv[i + 1], i + 2
        elif argv[i] == "--only" and i + 1 < len(argv):
            only, i = argv[i + 1], i + 2
        else:
            print("usage: jobs-check.sh [--root DIR] [--only RULE]", file=sys.stderr)
            return 2
    found = run(root, only)
    for f in found:
        print("FAIL " + f)
    print("jobs-check: FAIL %d" % len(found))
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
