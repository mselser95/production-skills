#!/usr/bin/env bash
# sqlserver-check.sh - hermetic static gate for the db-sqlserver module (SQL Server on Linux). No docker, no network, seconds. Allowlist-based, fails closed.
#   sqlserver-check.sh [--root DIR] [--manifest] [--only RULE]     (DIR is the repository root, or the module source dir: it holds sqlserver/ and scripts/)
# One `FAIL <RULE>: ...` line per finding; exit 1 if any, else `FAIL 0`. YAML, ini and SQL are PARSED (never one spelling grepped).
# Scope: EVERY rule walks the unit directory sqlserver/ and the module's OWN scripts by the explicit MODULE_SCRIPTS list below. The repository's
# scripts/ directory is shared by other modules and is never walked (a foreign script with any shape must not turn this unit red).
# Rules:
#   MODULE-JSON  manifest is exactly the database/sqlserver unit, placement sqlserver/** and scripts/** (only with --manifest); every placed script is on MODULE_SCRIPTS
#   REPO-YAML    repo.yaml (assembled repository) is parsed and lists the unit database/sqlserver at path sqlserver
#   IMAGE-PIN    compose image is tag@sha256 digest and equals image.lock; no latest        STALE  verified_utc within 365 days
#   HARDENING    compose is a strict YAML subset; every key/service/volume/tmpfs/env/entrypoint is on an allowlist; EVERY service has cap_drop ALL, read_only,
#                no-new-privileges, cpus, mem_limit, pids_limit, a non-root user; no host network, privileged, docker.sock; the licence variable is passed through, never set
#   PORTS        the only published port is 127.0.0.1:1433 of the server service
#   SECRETS      no password/key/credentialed URL in the unit; compose and argv carry no password; examples are change-me; no secret material in the tree
#   CONF         conf/mssql.conf parsed as ini: sections/keys on an allowlist, no duplicate, agent off, telemetry off, memory limit typed and bounded by mem_limit
#   TLS          forced encryption, TLS 1.2 only, AEAD ciphers only, certificate paths; the ONE sqlcmd wrapper verifies (-N, CA via SSL_CERT_FILE, never -C); key material modes
#   ROLE         05-admin/10-server/30-roles.sql tokenised: every statement shape on an exact allowlist; every (role, privilege, securable) grant in set equality
#                with the pinned table; no CONTROL, no ALTER ANY, no GRANT OPTION, no db_owner/sysadmin for an application account; contained users only
#   SA-DISABLED  sa is disabled by the bootstrap and used by exactly one call (creating the administrator); no other script logs in as sa
#   DB-FILES     CREATE DATABASE: CONTAINMENT PARTIAL, explicit SIZE/MAXSIZE/FILEGROWTH in fixed MB for every file (never a percentage)
#   DBSETTINGS   auto-shrink/auto-close off, Query Store ON (typed parameters), page verify CHECKSUM, trustworthy off, recovery model; settings.table equals the required table
#   ISOLATION    READ_COMMITTED_SNAPSHOT ON and ALLOW_SNAPSHOT_ISOLATION ON are set (the isolation decision is a rule, not a default)
#   MIGRATION    NNNN_snake.sql contiguous, an ALLOWLIST of statement kinds (CREATE TABLE app.x, ALTER TABLE app.x ADD one item, CREATE INDEX, CREATE VIEW); no DROP, no GRANT, no USE, no EXEC, no transaction control
#   SCHEMA       every table: schema app, one NAMED primary key saying CLUSTERED or NONCLUSTERED (no heap), types allowlisted, no float/money/datetime, money columns decimal; the ledger too
#   XACT-ABORT   every migration starts with SET XACT_ABORT ON
#   VIEW-STAR    no SELECT * in a view or a query file        NOLOCK  no NOLOCK / READUNCOMMITTED / READ UNCOMMITTED anywhere in the unit's SQL
#   TREE         the unit's directory listing is a closed allowlist (compose reads .env and override files)
#   COMPOSE      lib.sh dc() is the only `docker compose`; proved with a fake docker under a hostile COMPOSE_* environment and a hostile .env
#   RUNNER       migrate.sh keeps the applock, the policy-verdict gate, the ledger insert in the same transaction, the checksum drift refusal
#   BACKUP       backup.sh runs WITH CHECKSUM, COMPRESSION as app_backup only
#   PROBE        the live script keeps every required probe name; the live-mutants lane has at least eight mutants
#   LIVE-WAITS   every wait in the live scripts has a deadline; every compose call there goes through a timeout
#   DOCS         README states the Developer-edition limit and licence acceptance, the isolation/containment/TLS/Query Store decisions, health queries; PRACTICES.md exists
#   CLIENT       README's client guidance requires Encrypt=True with TrustServerCertificate=False and never the opposite
set -uo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
MANIFEST=0; ONLY=; BATCH=
usage() { echo "usage: sqlserver-check.sh [--root DIR] [--manifest] [--only RULE]" >&2; exit 2; }
while [ "$#" -gt 0 ]; do
  case $1 in
    --root) [ "$#" -ge 2 ] || usage; R=$(cd "$2" && pwd); shift 2;;
    --manifest) MANIFEST=1; shift;;
    --batch) [ "$#" -ge 2 ] || usage; BATCH=$2; shift 2;;
    --only) [ "$#" -ge 2 ] || usage; ONLY=$2; shift 2;;
    *) usage;;
  esac
done
PYARGS=("$R" "$MANIFEST" "$ONLY"); [ -z "${BATCH:-}" ] || PYARGS=(--batch "$BATCH")
exec python3 -I - ${PYARGS[@]+"${PYARGS[@]}"} <<'PY'
import sys
NEUTER = set()  # neuter-anchor: the neuter script swaps this line in a COPY to disable one rule
_MEMO = {}  # per process: results of the bash probes below, keyed by the BYTES they read (a --batch run checks many copies; the same bytes give the same answer)
def _bytes(p):
    try: return open(p, "rb").read()
    except OSError: return None
def _main(R, MANIFEST, ONLY):
    import json, os, re, sys, datetime, subprocess, tempfile, importlib.util
    M = R + "/sqlserver"
    MODULE_SCRIPTS = ["scripts/sqlserver-check.sh", "scripts/sqlserver-live.sh", "scripts/tests/sqlserver-selftest.sh", "scripts/tests/sqlserver-neuter.sh",
                      "scripts/tests/sqlserver-live-mutants.sh", "scripts/tests/sqlserver-assembled.sh"]
    fails = []
    def fail(rule, msg):
        if rule in NEUTER: return
        if not ONLY or rule == ONLY: fails.append("FAIL %s: %s" % (rule, msg))
    def rd(p):
        try: return open(p, encoding="utf-8").read()
        except (OSError, UnicodeDecodeError): fail("MODULE-JSON" if p.endswith("module.json") else "TREE", "missing, unreadable or not UTF-8: " + p[len(R)+1:]); return ""
    def lock(p):
        d = {}
        for l in rd(p).splitlines():
            if l.strip() and not l.lstrip().startswith("#") and " = " in l:
                k, v = l.split(" = ", 1); d[k.strip()] = v.strip()
        return d
    DIG = re.compile(r"^sha256:[0-9a-f]{64}$")
    def code(t): return "\n".join(l for l in t.splitlines() if not l.lstrip().startswith("#"))
    # ---------- a strict YAML subset (block maps, block lists, flow lists/maps, scalars); anything else raises ----------
    class YErr(Exception): pass
    def ycut(line):
        q = None
        for i, ch in enumerate(line):
            if q:
                if ch == q: q = None
            elif ch in "\"'": q = ch
            elif ch == "#" and (i == 0 or line[i-1] in " \t"): return line[:i]
        return line
    def yscalar(t):
        t = t.strip()
        if t[:1] == '"':
            if len(t) < 2 or t[-1] != '"': raise YErr("bad double quote: " + t)
            return re.sub(r'\\(["\\])', r"\1", t[1:-1])
        if t[:1] == "'":
            if len(t) < 2 or t[-1] != "'": raise YErr("bad single quote: " + t)
            return t[1:-1].replace("''", "'")
        if t == "" or t[0] in "&*!|>%@`" or " #" in t: raise YErr("unsupported scalar: " + t)
        if t in ("true", "false"): return t == "true"
        if t in ("null", "~"): return None
        if re.fullmatch(r"-?\d+", t): return int(t)
        if re.fullmatch(r"-?\d+\.\d+", t): return float(t)
        return t
    def yflow(s, i, key=False):
        while i < len(s) and s[i] == " ": i += 1
        if i >= len(s): raise YErr("unexpected end of flow value")
        c = s[i]
        if c == "[":
            i += 1; out = []
            while True:
                while s[i] == " ": i += 1
                if s[i] == "]": return out, i + 1
                v, i = yflow(s, i); out.append(v)
                while s[i] == " ": i += 1
                if s[i] == ",": i += 1
                elif s[i] != "]": raise YErr("bad flow list")
        if c == "{":
            i += 1; out = {}
            while True:
                while s[i] == " ": i += 1
                if s[i] == "}": return out, i + 1
                k, i = yflow(s, i, True)
                while s[i] == " ": i += 1
                if s[i] != ":": raise YErr("bad flow map")
                v, i = yflow(s, i + 1); out[k] = v
                while s[i] == " ": i += 1
                if s[i] == ",": i += 1
                elif s[i] != "}": raise YErr("bad flow map")
        if c in "\"'":
            j = i + 1
            while j < len(s) and s[j] != c:
                j += 2 if (c == '"' and s[j] == "\\") else 1
            return yscalar(s[i:j+1]), j + 1
        j = i
        while j < len(s) and s[j] not in ",]}" and not (key and s[j] == ":"): j += 1
        return yscalar(s[i:j]), j
    def yvalue(rest):
        if rest[0] in "[{":
            v, i = yflow(rest, 0)
            if rest[i:].strip(): raise YErr("trailing text after flow value: " + rest)
            return v
        return yscalar(rest)
    def ykv(c):
        q = None
        for i, ch in enumerate(c):
            if q:
                if ch == q: q = None
            elif ch in "\"'": q = ch
            elif ch == ":" and (i + 1 == len(c) or c[i+1] == " "): return yscalar(c[:i]), c[i+1:].strip()
        return None
    def ymap(L, i, ind):
        d = {}
        while i < len(L) and L[i][0] == ind:
            c = L[i][1]
            if c.startswith("- ") or c == "-": raise YErr("list item inside a mapping: " + c)
            kv = ykv(c)
            if not kv: raise YErr("not a key: value line: " + c)
            k, rest = kv
            if k in d: raise YErr("duplicate key " + str(k))
            if rest == "":
                if i + 1 < len(L) and L[i+1][0] > ind: v, i = yblock(L, i + 1, L[i+1][0])
                elif i + 1 < len(L) and L[i+1][0] == ind and L[i+1][1].startswith("- "): v, i = yseq(L, i + 1, ind)
                else: v = None; i += 1
            else: v = yvalue(rest); i += 1
            d[k] = v
        if i < len(L) and L[i][0] > ind: raise YErr("bad indentation near: " + L[i][1])
        return d, i
    def yseq(L, i, ind):
        out = []
        while i < len(L) and L[i][0] == ind and (L[i][1].startswith("- ") or L[i][1] == "-"):
            rest = L[i][1][1:].strip()
            if rest == "":
                if i + 1 < len(L) and L[i+1][0] > ind: v, i = yblock(L, i + 1, L[i+1][0])
                else: v = None; i += 1
            elif rest[0] not in "\"'[{" and ykv(rest):
                L[i] = (ind + 2, rest); v, i = ymap(L, i, ind + 2)
            else: v = yvalue(rest); i += 1
            out.append(v)
        return out, i
    def yblock(L, i, ind):
        return yseq(L, i, ind) if (L[i][1].startswith("- ") or L[i][1] == "-") else ymap(L, i, ind)
    def yaml_load(text):
        L = []
        for raw in text.split("\n"):
            c = ycut(raw).rstrip()
            if not c.strip(): continue
            lead = c[:len(c) - len(c.lstrip())]
            if "\t" in lead: raise YErr("tab indentation")
            if c.strip() in ("---", "..."): raise YErr("document markers are outside the subset")
            L.append((len(lead), c.strip()))
        if not L: return {}
        v, i = yblock(L, 0, L[0][0])
        if i != len(L): raise YErr("unparsed lines from: " + L[i][1])
        return v
    def ystrings(v):
        if isinstance(v, str): yield v
        elif isinstance(v, dict):
            for k, x in v.items(): yield from ystrings(x)
        elif isinstance(v, list):
            for x in v: yield from ystrings(x)
    sys.dont_write_bytecode = True
    # ---------- unit file inventory: a CLOSED set ----------
    ACCTS = ("sa", "ops_admin", "app_rw", "app_ro", "app_migrator", "app_backup", "monitor")
    FIXED = {".gitignore", "Makefile", "README.md", "PRACTICES.md", "image.lock", "compose.yml", "conf/mssql.conf", "conf/settings.table",
             "migrations/README.md", "observability/health-queries.sql", "compose.observability.yml", "observability/RUNBOOK.md", "observability/image.lock",
             "observability/mssql.collector.yml", "observability/prometheus.yml", "observability/required-metrics.txt", "observability/alerts/mssql.rules.yml",
             "observability/alerts/mssql.rules.test.yml", "secrets/mssql_exporter_config.example", "secrets/.gitignore", "secrets/README.md"}
    FIXED |= {"bootstrap/%s.sh" % n for n in ("lib", "dc", "entrypoint", "sql", "healthcheck", "tls-init", "init", "backup", "migrate", "sa-probe", "caller")}
    FIXED |= {"bootstrap/%s.sql" % n for n in ("05-admin", "10-server", "12-governor", "15-msdb", "20-database", "ledger", "30-roles")} | {"bootstrap/migration_policy.py"}
    FIXED |= {"secrets/mssql_%s_password.example" % a for a in ACCTS}
    PATTERN = [re.compile(r"^migrations/[0-9]{4}_[a-z][a-z0-9_]*\.sql$"), re.compile(r"^queries/[a-z][a-z0-9_]*\.sql$")]
    present = []
    if os.path.isdir(M):
        for dp, dn, fn in os.walk(M):
            dn.sort()
            for f in sorted(fn): present.append(os.path.relpath(os.path.join(dp, f), M))
            for d in dn:
                if os.path.islink(os.path.join(dp, d)): fail("TREE", "symlinked directory %s" % d)
    else: fail("TREE", "sqlserver/ is missing")
    for rel in present:
        full = M + "/" + rel
        if os.path.islink(full) or not os.path.isfile(full): fail("TREE", "%s is not a regular file" % rel)
        elif rel not in FIXED and not any(p.match(rel) for p in PATTERN):
            fail("TREE", "%s is not on the unit's file allowlist (compose reads .env and override files, the server reads its option files)" % rel)
    for rel in sorted(FIXED):
        if rel not in present: fail("TREE", "%s is missing" % rel)
    def sqltxt(rel): return rd(M + "/" + rel)

    # ---------- the one classifier, loaded from the unit (the policy service's verdict comes from the same file) ----------
    MP = None
    try:
        spec = importlib.util.spec_from_file_location("migration_policy", M + "/bootstrap/migration_policy.py")
        MP = importlib.util.module_from_spec(spec); spec.loader.exec_module(MP)
    except Exception as e: fail("MIGRATION", "migration_policy.py does not load: %s" % e)

    # ---------- MODULE-JSON / REPO-YAML ----------
    EXPECT = {"id": "db-sqlserver", "requires": [], "conflicts": [], "source": ".", "slots": {}, "unit_kind": "database",
              "placement": {"sqlserver/**": "root", "scripts/**": "root"}, "units": [{"id": "sqlserver", "kind": "database", "language": "sqlserver", "path": "sqlserver"}]}
    if MANIFEST:
        try:
            if json.loads(rd(R + "/module.json")) != EXPECT: fail("MODULE-JSON", "module.json must be exactly the database/sqlserver unit with placement sqlserver/** and scripts/**")
        except ValueError as e: fail("MODULE-JSON", "unreadable: %s" % e)
        for dp, dn, fn in os.walk(R + "/scripts"):
            for f in fn:
                rel = os.path.relpath(os.path.join(dp, f), R)
                if rel not in MODULE_SCRIPTS: fail("MODULE-JSON", "%s is placed by scripts/** but is not on MODULE_SCRIPTS (so no rule would scan it)" % rel)
        for rel in MODULE_SCRIPTS:
            if not os.path.isfile(R + "/" + rel): fail("MODULE-JSON", "%s (a module script) is missing" % rel)
    if os.path.isfile(R + "/repo.yaml"):
        try:
            ry = yaml_load(rd(R + "/repo.yaml"))
            units = ry.get("units") if isinstance(ry, dict) else None
            want = {"id": "sqlserver", "kind": "database", "language": "sqlserver", "path": "sqlserver"}
            if not isinstance(units, list) or not any(isinstance(u, dict) and all(u.get(k) == v for k, v in want.items()) for u in units):
                fail("REPO-YAML", "repo.yaml has no unit database/sqlserver at path sqlserver")
        except (YErr, IndexError) as e: fail("REPO-YAML", "repo.yaml is outside the supported YAML subset: %s" % e)

    # ---------- IMAGE-PIN / STALE ----------
    il = lock(M + "/image.lock")
    if not il.get("sqlserver.image") or il.get("sqlserver.tag", "latest") in ("latest", "") or not DIG.match(il.get("sqlserver.digest", "")):
        fail("IMAGE-PIN", "image.lock needs image, a non-latest tag and a sha256 digest")
    if not il.get("policy.image") or il.get("policy.tag", "latest") in ("latest", "") or not DIG.match(il.get("policy.digest", "")):
        fail("IMAGE-PIN", "image.lock needs the policy image, a non-latest tag and a sha256 digest")
    try:
        if (datetime.date.today() - datetime.date.fromisoformat(il["verified_utc"])).days > 365: fail("STALE", "image.lock verified_utc is over 365 days old")
    except Exception: fail("STALE", "image.lock has no valid verified_utc")

    # ---------- compose ----------
    try:
        d = yaml_load(rd(M + "/compose.yml"))
        if not isinstance(d, dict): raise YErr("not a mapping")
    except (YErr, IndexError) as e:
        fail("HARDENING", "compose.yml is outside the supported YAML subset: %s" % e); d = {}
    for k in d:
        if k not in {"name", "services", "volumes", "secrets"}: fail("HARDENING", "top-level key %r is not allowed (include, extends and friends are refused)" % k)
    for k, v in (d.get("volumes") or {}).items():
        if v != {}: fail("HARDENING", "top-level volume %s must be {}" % k)
    dsecs = set()
    for k, v in (d.get("secrets") or {}).items():
        dsecs.add(k)
        if v != {"file": "${SQLSERVER_SECRETS_DIR:-./secrets}/" + k}: fail("SECRETS", "secret %s must be exactly {file: ${SQLSERVER_SECRETS_DIR:-./secrets}/%s}" % (k, k))
    SVC_KEYS = {"image", "user", "read_only", "cap_drop", "cap_add", "security_opt", "cpus", "mem_limit", "pids_limit", "ports", "environment", "tmpfs", "volumes", "secrets", "healthcheck", "depends_on", "restart", "entrypoint", "profiles", "network_mode"}
    SVC_NEED = ("image", "user", "read_only", "cap_drop", "security_opt", "cpus", "mem_limit", "pids_limit")
    ENV_ALLOW = {"HOME": r"/tmp", "MIGRATIONS_DIR": r"/migrations", "ACCEPT_EULA": r"\$\{ACCEPT_EULA:-\}", "MSSQL_PID": r"Developer"}
    ENV_SVC = {"ACCEPT_EULA": {"sqlserver"}, "MSSQL_PID": {"sqlserver"}, "MIGRATIONS_DIR": {"bootstrap"}}
    ENTRYPOINTS = {"sqlserver": ["bash", "/bootstrap/entrypoint.sh"], "bootstrap": ["bash", "/bootstrap/init.sh"], "backup": ["bash", "/bootstrap/backup.sh"],
                   "policy": ["python3", "-I", "-B", "/bootstrap/migration_policy.py", "--verdict", "/migrations", "/var/tmp/verdict"]}
    VOL_ALLOW = {"sqlserver": ["mssql-data:/var/opt/mssql", "./conf/mssql.conf:/var/opt/mssql/mssql.conf:ro", "./bootstrap:/bootstrap:ro"],
                 "bootstrap": ["./bootstrap:/bootstrap:ro", "./migrations:/migrations:ro", "policy_verdict:/verdict:ro"], "backup": ["./bootstrap:/bootstrap:ro"],
                 "policy": ["./bootstrap:/bootstrap:ro", "./migrations:/migrations:ro", "policy_verdict:/var/tmp"]}
    SEC_ALLOW = {"sqlserver": {"mssql_ca", "mssql_server_cert", "mssql_server_key", "mssql_sa_password", "mssql_ops_admin_password", "mssql_monitor_password"},
                 "bootstrap": {"mssql_ca", "mssql_sa_password", "mssql_ops_admin_password", "mssql_app_rw_password", "mssql_app_ro_password", "mssql_app_migrator_password", "mssql_app_backup_password", "mssql_monitor_password"},
                 "backup": {"mssql_ca", "mssql_app_backup_password"}, "policy": set()}
    PORTS_OK = ["127.0.0.1:${SQLSERVER_PORT:-}:1433"]
    ENVPW = re.compile(r"\b\w*(?:PWD|PASSWORD|PASSWD|SECRET|TOKEN)\w*=\S", re.I)
    want_img = "%s:%s@%s" % (il.get("sqlserver.image"), il.get("sqlserver.tag"), il.get("sqlserver.digest"))
    want_pol = "%s:%s@%s" % (il.get("policy.image"), il.get("policy.tag"), il.get("policy.digest"))
    sv_all = d.get("services")
    if not isinstance(sv_all, dict) or set(sv_all) != set(ENTRYPOINTS): fail("HARDENING", "services must be exactly %s" % sorted(ENTRYPOINTS)); sv_all = sv_all if isinstance(sv_all, dict) else {}
    mem_mb = 0
    for name, sv in sv_all.items():
        if not isinstance(sv, dict): fail("HARDENING", "service %s is not a mapping" % name); continue
        w = "service %s" % name
        for k in sv:
            if k not in SVC_KEYS: fail("HARDENING", "%s: key %r is not on the allowlist" % (w, k))
        for k in SVC_NEED:
            if sv.get(k) in (None, 0, "0", [], ""): fail("HARDENING", "%s: %s is required" % (w, k))
        if sv.get("image") != (want_pol if name == "policy" else want_img): fail("IMAGE-PIN", "%s: image %r differs from image.lock (image:tag@digest)" % (w, sv.get("image")))
        if sv.get("cap_drop") != ["ALL"]: fail("HARDENING", "%s: cap_drop must be exactly [ALL]" % w)
        if sv.get("cap_add") != (["NET_BIND_SERVICE"] if name == "sqlserver" else None): fail("HARDENING", "%s: cap_add must be exactly [NET_BIND_SERVICE] on the server (sqlservr's file capability) and absent on the jobs" % w)
        if sv.get("read_only") is not True: fail("HARDENING", "%s: read_only must be true" % w)
        if sv.get("security_opt") != ["no-new-privileges:true"]: fail("HARDENING", "%s: security_opt must be exactly [no-new-privileges:true]" % w)
        if not re.fullmatch(r"[1-9]\d*:[1-9]\d*", str(sv.get("user", "0"))): fail("HARDENING", "%s: user must be a non-root uid:gid (gid non-zero too)" % w)
        if sv.get("restart", "no") != "no": fail("HARDENING", "%s: restart must be \"no\" or absent" % w)
        if not set(sv.get("profiles") or []) <= {"backup"}: fail("HARDENING", "%s: unknown profile" % w)
        if name == "policy":
            if sv.get("network_mode") != "none": fail("HARDENING", "%s: the policy service must have network_mode none (it reads files and writes one; no network)" % w)
        elif sv.get("network_mode") not in (None, "service:sqlserver") or (sv.get("network_mode") and name == "sqlserver"): fail("HARDENING", "%s: network_mode may only be service:sqlserver on the jobs (never host)" % w)
        if sv.get("ports") not in (None, PORTS_OK) or (sv.get("ports") and name != "sqlserver"): fail("PORTS", "%s: ports must be exactly %s on the server only, got %r" % (w, PORTS_OK, sv.get("ports")))
        if sv.get("tmpfs") != ["/tmp"]: fail("HARDENING", "%s: tmpfs must be exactly [/tmp]" % w)
        vols = sv.get("volumes") or []
        if not all(isinstance(v, str) for v in vols) or sorted(vols) != sorted(VOL_ALLOW.get(name, [])): fail("HARDENING", "%s: volumes must be exactly %s, got %s (long syntax is refused)" % (w, VOL_ALLOW.get(name, []), vols))
        sec = sv.get("secrets") or []
        for s_ in sec:
            if s_ not in dsecs: fail("SECRETS", "%s: secret %r is not declared" % (w, s_))
            if s_ not in SEC_ALLOW.get(name, set()): fail("SECRETS", "%s: secret %r is not on this service's allowlist" % (w, s_))
        env = sv.get("environment") or {}
        if not isinstance(env, dict): fail("SECRETS", "%s: environment must be a mapping" % w); env = {}
        for k, v in env.items():
            if k not in ENV_ALLOW: fail("SECRETS", "%s: environment variable %s is not on the allowlist %s" % (w, k, sorted(ENV_ALLOW)))
            elif not re.fullmatch(ENV_ALLOW[k], str(v)): fail("SECRETS" if k != "ACCEPT_EULA" else "HARDENING", "%s: environment %s=%r is outside its allowed value (the licence is accepted by the operator, never preset)" % (w, k, v))
            elif k in ENV_SVC and name not in ENV_SVC[k]: fail("SECRETS", "%s: environment %s does not belong here" % (w, k))
        if name == "sqlserver" and set(env) != {"ACCEPT_EULA", "MSSQL_PID", "HOME"}: fail("HARDENING", "%s: environment must be exactly ACCEPT_EULA (passed through), MSSQL_PID=Developer, HOME" % w)
        dep = sv.get("depends_on")
        DEP_WANT = {"bootstrap": {"sqlserver": {"condition": "service_healthy"}, "policy": {"condition": "service_completed_successfully"}}, "backup": {"sqlserver": {"condition": "service_healthy"}}}
        if dep != DEP_WANT.get(name): fail("HARDENING", "%s: depends_on must be exactly %s (the runner starts only after the policy service completed successfully; the server and the policy service depend on nothing)" % (w, DEP_WANT.get(name)))
        if any("policy_verdict" in str(v_) and not str(v_).endswith(":ro") for v_ in vols) and name != "policy": fail("HARDENING", "%s: only the policy service may mount policy_verdict read-write" % w)
        hcd = sv.get("healthcheck")
        if (name == "sqlserver") != (hcd is not None) or (hcd is not None and (not isinstance(hcd, dict) or set(hcd) - {"test", "interval", "timeout", "retries", "start_period"} or hcd.get("test") != ["CMD", "bash", "/bootstrap/healthcheck.sh"])):
            fail("HARDENING", "%s: only the server has a healthcheck and it is the verified-TLS /bootstrap/healthcheck.sh" % w)
        if sv.get("entrypoint") != ENTRYPOINTS.get(name): fail("HARDENING", "%s: entrypoint must be %s" % (w, ENTRYPOINTS.get(name)))
        if name == "sqlserver":
            m = re.fullmatch(r"(\d+)([mg])", str(sv.get("mem_limit", "")))
            mem_mb = int(m.group(1)) * (1024 if m.group(2) == "g" else 1) if m else 0
        for s in ystrings({k: v for k, v in sv.items() if k != "environment"}):
            if ENVPW.search(s): fail("SECRETS", "%s: a password in env or argv: %s" % (w, s[:60]))
            for tok in s.split():
                if re.match(r"^--pass(wor)?d?(=|$)", tok): fail("SECRETS", "%s: password option on argv: %s" % (w, tok[:30]))
    hs = code(rd(M + "/bootstrap/healthcheck.sh"))
    if "sql.sh ops_admin" not in hs or "SELECT 1" not in hs: fail("HARDENING", "healthcheck.sh must run SELECT 1 through the verified-TLS wrapper as ops_admin")

    # ---------- SECRETS (files) ----------
    PW = re.compile(r"(?i)(?:pwd|password|passwd|secret|token)\w*[ \t]*[=:][ \t]*[\"']?(?!change-me)(?![$(/<{\[\-])[A-Za-z0-9+/_!@#%^&*.\-]{8,}")
    URLCRED = re.compile(r"://[^/\s:@]+:[^/\s@]+@")
    for rel in present:
        if rel.endswith(".example"):
            if rd(M + "/" + rel) != "change-me\n": fail("SECRETS", "%s must hold exactly the placeholder change-me" % rel)
            continue
        if rel.startswith("secrets/") and rel not in FIXED: fail("SECRETS", "%s: secret material inside the unit" % rel)
        t = rd(M + "/" + rel) if rel in FIXED or any(p.match(rel) for p in PATTERN) else ""
        if PW.search(t) or URLCRED.search(t) or re.search(r"BEGIN [A-Z ]*PRIVATE KEY", t): fail("SECRETS", "%s: a password, credentialed URL or key block" % rel)
    for rel in ("scripts/sqlserver-live.sh",):
        t = rd(R + "/" + rel) if os.path.isfile(R + "/" + rel) else ""
        if PW.search(code(t)) or URLCRED.search(t): fail("SECRETS", "%s: a password or credentialed URL" % rel)

    # ---------- CONF / TLS: mssql.conf parsed as ini ----------
    conf, sect, seen = {}, None, set()
    for ln in rd(M + "/conf/mssql.conf").splitlines():
        s = ln.strip()
        if not s: continue
        m = re.fullmatch(r"\[([a-z]+)\]", s)
        if m: sect = m.group(1); continue
        m = re.fullmatch(r"([a-z][a-z0-9]*)\s*=\s*(\S.*)", s)
        if not m or sect is None: fail("CONF", "unparsable line in mssql.conf: %r" % s[:40]); continue
        key = (sect, m.group(1).lower())
        if key in seen: fail("CONF", "duplicate key %s.%s (the server takes the LAST)" % key)
        seen.add(key); conf[key] = m.group(2).strip()
    CONF_ALLOW = {("network", "tcpport"), ("network", "forceencryption"), ("network", "tlsprotocols"), ("network", "tlsciphers"), ("network", "tlscert"), ("network", "tlskey"),
                  ("memory", "memorylimitmb"), ("sqlagent", "enabled"), ("telemetry", "customerfeedback"), ("traceflag", "traceflag0")}
    for k in conf:
        if k not in CONF_ALLOW: fail("CONF", "mssql.conf key %s.%s is not on the allowlist" % k)
    def need(rule, k, ok, why):
        if conf.get(k) is None or not ok(conf[k]): fail(rule, "mssql.conf %s.%s must be %s (got %r)" % (k[0], k[1], why, conf.get(k)))
    need("CONF", ("network", "tcpport"), lambda v: v == "1433", "1433")
    need("CONF", ("sqlagent", "enabled"), lambda v: v.lower() == "false", "false (the agent is not needed and widens the surface)")
    need("CONF", ("telemetry", "customerfeedback"), lambda v: v.lower() == "false", "false")
    need("CONF", ("traceflag", "traceflag0"), lambda v: v == "2422", "2422 (without it Resource Governor does not abort a request past REQUEST_MAX_CPU_TIME_SEC)")
    need("CONF", ("memory", "memorylimitmb"), lambda v: v.isdigit() and 1024 <= int(v) <= max(1024, int(mem_mb * 0.75)), "an integer from 1024 to 75%% of the server's mem_limit (%d MB)" % mem_mb)
    need("TLS", ("network", "forceencryption"), lambda v: v == "1", "1 (encryption is forced for every client)")
    need("TLS", ("network", "tlsprotocols"), lambda v: v == "1.2", "1.2 (no older protocol)")
    AEAD = {"ECDHE-RSA-AES256-GCM-SHA384", "ECDHE-RSA-AES128-GCM-SHA256", "ECDHE-ECDSA-AES256-GCM-SHA384", "ECDHE-ECDSA-AES128-GCM-SHA256"}
    need("TLS", ("network", "tlsciphers"), lambda v: bool(v) and set(v.split(":")) <= AEAD, "a list of ECDHE AES-GCM ciphers only")
    need("TLS", ("network", "tlscert"), lambda v: v == "/run/secrets/mssql_server_cert", "/run/secrets/mssql_server_cert")
    need("TLS", ("network", "tlskey"), lambda v: v == "/run/secrets/mssql_server_key", "/run/secrets/mssql_server_key")
    sqlsh = code(rd(M + "/bootstrap/sql.sh"))
    if sqlsh.count("sqlcmd") != 1 or not re.search(r"exec /opt/mssql-tools18/bin/sqlcmd -S localhost,1433 -N -U ", sqlsh) or "SSL_CERT_FILE=/run/secrets/mssql_ca" not in sqlsh: fail("TLS", "sql.sh must call sqlcmd with -N and trust only the CA through SSL_CERT_FILE=/run/secrets/mssql_ca")
    for rel in sorted(f for f in present if f.endswith(".sh")) + [r for r in ("scripts/sqlserver-live.sh",) if os.path.isfile(R + "/" + r)]:
        t = code(rd((M + "/" + rel) if rel in present else (R + "/" + rel)))
        if re.search(r"(?<![\w-])-C(?![\w-])", t) or re.search(r"(?i)trustservercertificate\s*[=:]\s*(true|yes|1)\b", t) or re.search(r"(?i)\bencrypt\s*[=:]\s*(false|no|0|disable|optional)\b", t): fail("TLS", "%s: trusting the server certificate (-C / TrustServerCertificate) is refused" % rel)
        if rel == "scripts/sqlserver-live.sh":
            marked = [l_ for l_ in t.split("\n") if "# tls-negative-probe" in l_ and "sqlcmd" in l_]
            if len(marked) > 1 or any(" -N " not in l_ for l_ in marked): fail("TLS", "the live script may hold ONE marked negative sqlcmd probe, with -N")
            t = "\n".join(l_ for l_ in t.split("\n") if "# tls-negative-probe" not in l_)
        if rel != "bootstrap/sql.sh" and re.search(r"sqlcmd", t): fail("TLS", "%s: sqlcmd outside the one verified-TLS wrapper sql.sh" % rel)
    ti = rd(M + "/bootstrap/tls-init.sh")
    if "umask 077" not in ti or "chmod 0400" not in ti or not re.search(r"-days (\d+)", ti) or int(re.search(r"-days (\d+)", ti).group(1)) > 90: fail("TLS", "tls-init.sh must umask 077, chmod 0400 and issue short-lived (<= 90 days) certificates")

    # ---------- ROLE / SA-DISABLED: tokenised statements, exact allowlists ----------
    def stmts(rel):
        if MP is None: return []
        return [MP.canon(st) for st in MP.statements(sqltxt(rel)) if st[0][0] != "go"]
    def pwdecl(var, hexv): return r"DECLARE @%s nvarchar ?\(128\) = CAST ?\(0x \$\(%s\) AS nvarchar ?\(128\)\)" % (var, hexv)
    def mkexec(stmt, var, tail): return [r"DECLARE @%s nvarchar ?\(400\) = N'%s' \+ QUOTENAME ?\(@%s, N''''\) \+ N'%s'" % (var.replace("pw_", "sql_"), stmt, var, tail), r"EXEC ?\(@%s\)" % var.replace("pw_", "sql_")]
    A05 = [pwdecl("pw_ops", "OPS_ADMIN_HEX"), *mkexec("CREATE LOGIN ops_admin WITH PASSWORD = ", "pw_ops", ", CHECK_POLICY = ON, DEFAULT_DATABASE = master"), r"ALTER SERVER ROLE sysadmin ADD MEMBER ops_admin"]
    A10 = [r"EXEC sp_configure N'contained database authentication', 1", r"RECONFIGURE", r"IF SUSER_ID ?\(N'monitor'\) IS NOT NULL DROP LOGIN monitor", pwdecl("pw_monitor", "MONITOR_HEX"),
           *mkexec("CREATE LOGIN monitor WITH PASSWORD = ", "pw_monitor", ", CHECK_POLICY = ON, DEFAULT_DATABASE = master"), r"GRANT VIEW SERVER STATE TO monitor", r"ALTER LOGIN sa DISABLE"]
    A30 = [r"IF DATABASE_PRINCIPAL_ID ?\(N'(r_app_rw|r_app_ro|r_migrator)'\) IS NULL CREATE ROLE \1 AUTHORIZATION dbo", r"DROP USER IF EXISTS (app_rw|app_ro|app_migrator|app_backup)",
           r"ALTER ROLE (r_app_rw ADD MEMBER app_rw|r_app_ro ADD MEMBER app_ro|r_migrator ADD MEMBER app_migrator|db_backupoperator ADD MEMBER app_backup)"]
    for a in ("app_rw", "app_ro", "app_migrator", "app_backup"):
        A30 += [pwdecl("pw_" + a, a.upper() + "_HEX"), *mkexec("CREATE USER %s WITH PASSWORD = " % a, "pw_" + a, ", DEFAULT_SCHEMA = app")]
    GRANTS = {("r_app_rw", "SELECT", "SCHEMA::app"), ("r_app_rw", "INSERT", "SCHEMA::app"), ("r_app_rw", "UPDATE", "SCHEMA::app"), ("r_app_rw", "DELETE", "SCHEMA::app"),
              ("r_app_ro", "SELECT", "SCHEMA::app"), ("r_migrator", "CREATE TABLE", ""), ("r_migrator", "CREATE VIEW", ""), ("r_migrator", "ALTER", "SCHEMA::app"),
              ("r_migrator", "REFERENCES", "SCHEMA::app"), ("r_migrator", "SELECT", "SCHEMA::app"), ("r_migrator", "SELECT", "OBJECT::migrations.ledger"),
              ("r_migrator", "INSERT", "OBJECT::migrations.ledger"), ("monitor", "VIEW SERVER STATE", "")}
    GRANT_RE = re.compile(r"^GRANT (?P<p>[A-Za-z ,]+?)(?: ON (?P<o>(?:SCHEMA|OBJECT)::[\w.]+))? TO (?P<r>\w+)$", re.I)
    BAD_WORDS = {"CONTROL", "IMPERSONATE", "OPTION", "DB_OWNER", "SECURITYADMIN", "SERVERADMIN", "DBCREATOR", "DB_DDLADMIN", "DB_SECURITYADMIN", "DB_ACCESSADMIN", "TAKE", "ALL", "ANY", "DB_DATAREADER", "DB_DATAWRITER", "PUBLIC"}
    got_grants = set()
    for rel, allow in (("bootstrap/05-admin.sql", A05), ("bootstrap/10-server.sql", A10), ("bootstrap/30-roles.sql", A30)):
        for st in stmts(rel):
            g = GRANT_RE.match(st)
            if g and not re.search(r"(?i)\b(ALL|ANY|CONTROL|OPTION)\b", st):
                for p in g.group("p").split(","): got_grants.add((g.group("r").lower(), re.sub(r"\s+", " ", p.strip()).upper(), (g.group("o") or "").replace("SCHEMA::APP", "SCHEMA::app").replace("OBJECT::MIGRATIONS.LEDGER", "OBJECT::migrations.ledger")))
                if rel == "bootstrap/05-admin.sql": fail("ROLE", "%s: a grant here: %s" % (rel, st[:70]))
                continue
            words = {x.upper() for x in re.findall(r"[A-Za-z_]+", st)}
            hit = (words & BAD_WORDS) - ({"SYSADMIN"} if False else set())
            if hit and not st.upper().startswith(("EXEC (N'CREATE", "DECLARE ")): fail("ROLE", "%s: forbidden privilege word %s in: %s" % (rel, sorted(hit), st[:70]))
            elif not any(re.fullmatch(p, st, re.I) for p in allow): fail("ROLE", "%s: statement is not on the allowlist: %s" % (rel, st[:90]))
    sysadm = [st for rel in ("bootstrap/10-server.sql", "bootstrap/30-roles.sql", "bootstrap/20-database.sql", "bootstrap/ledger.sql") for st in stmts(rel) if re.search(r"(?i)sysadmin|db_owner", st)]
    for st in sysadm: fail("ROLE", "sysadmin/db_owner appears outside 05-admin.sql: %s" % st[:70])
    if got_grants != {(a.lower(), b, c) for a, b, c in GRANTS}:
        fail("ROLE", "grant set differs from the pinned table: missing %s; extra %s" % (sorted({(a.lower(), b, c) for a, b, c in GRANTS} - got_grants), sorted(got_grants - {(a.lower(), b, c) for a, b, c in GRANTS})))
    WANT15 = [r"IF DATABASE_PRINCIPAL_ID ?\(N'monitor'\) IS NOT NULL DROP USER monitor", r"CREATE USER monitor FOR LOGIN monitor", r"GRANT SELECT ON OBJECT::dbo\.backupset TO monitor"]
    m15 = stmts("bootstrap/15-msdb.sql")
    if len(m15) != len(WANT15) or any(not re.fullmatch(w_, c_) for w_, c_ in zip(WANT15, m15)): fail("ROLE", "15-msdb.sql must hold exactly: a user for the monitor login in msdb and GRANT SELECT ON OBJECT::dbo.backupset (no role, no other grant). Found %s" % m15)
    for rel_ in ("bootstrap/05-admin.sql", "bootstrap/10-server.sql", "bootstrap/20-database.sql", "bootstrap/ledger.sql", "bootstrap/30-roles.sql", "bootstrap/backup.sh", "bootstrap/migrate.sh"):
        if re.search(r"(?i)msdb", rd(M + "/" + rel_)): fail("ROLE", "%s mentions msdb (only 15-msdb.sql may)" % rel_)
    if len([l_ for l_ in rd(M + "/bootstrap/init.sh").split("\n") if "msdb" in l_ and not l_.lstrip().startswith("#")]) != 1 or not re.search(r"(?m)^sq ops_admin -d msdb -i /bootstrap/15-msdb\.sql", rd(M + "/bootstrap/init.sh")): fail("ROLE", "init.sh must run 15-msdb.sql once, as ops_admin")
    s10 = stmts("bootstrap/10-server.sql")
    if "ALTER LOGIN sa DISABLE" not in [x.strip() for x in s10]: fail("SA-DISABLED", "10-server.sql must run ALTER LOGIN sa DISABLE")
    ini = code(rd(M + "/bootstrap/init.sh"))
    sa_calls = re.findall(r"(?m)^.*\bsq (?:--[a-z-]+ )*sa\b.*$", ini)
    if len(sa_calls) != 1 or "05-admin.sql" not in sa_calls[0]: fail("SA-DISABLED", "init.sh may log in as sa exactly once, to run 05-admin.sql (found %d)" % len(sa_calls))
    # structural: a standalone `sa` word, a -U flag, SQLCMDUSER or a user held in a variable reaches the server as sa; only sql.sh, one init.sh line and the healthcheck fallback may
    for rel in sorted(f for f in present if f.endswith(".sh") and f != "bootstrap/sql.sh"):
        t = code(rd(M + "/" + rel)); allowed = 1 if rel == "bootstrap/init.sh" else 0
        hits = [l_ for l_ in t.split("\n") if re.search(r"(?<![\w./-])sa(?![\w./-])", re.sub(r"\"[^\"]*\"", "", l_))]
        if rel == "bootstrap/tls-init.sh": hits = [l_ for l_ in hits if not l_.lstrip().startswith("for r in sa ")]
        if rel == "bootstrap/healthcheck.sh": hits = [l_ for l_ in hits if "bash /bootstrap/sql.sh --allow-sa sa " not in l_]; allowed = 0
        if rel == "bootstrap/sa-probe.sh": hits = [l_ for l_ in hits if "bash /bootstrap/sql.sh --allow-sa sa " not in l_]; allowed = 0
        if len(hits) > allowed: fail("SA-DISABLED", "%s: the sa principal appears outside the one allowed call (%s)" % (rel, hits[0].strip()[:60]))
        if re.search(r"SQLCMDUSER|(?<![\w-])-U(?![\w-])", t): fail("SA-DISABLED", "%s: a user is chosen outside sql.sh (-U / SQLCMDUSER)" % rel)
    if "allow_sa" not in sqlsh or "refused" not in sqlsh or '[ "$allow_sa" = 1 ] ||' not in sqlsh: fail("SA-DISABLED", "sql.sh must refuse the sa principal unless the caller opted in with --allow-sa")
    if "/proc/$PPID/cmdline" not in sqlsh or "caller_ok" not in sqlsh or "caller.sh" not in sqlsh or "*/bootstrap/" in sqlsh: fail("RUNNER", "sql.sh must decide the opt-outs by CALLER (/proc/$PPID/cmdline through caller.sh's caller_ok), not by an environment variable or a glob")
    CALL = [("--subst", ["bash", "/bootstrap/init.sh"], 0), ("--allow-sa", ["bash", "/bootstrap/init.sh"], 0), ("--allow-sa", ["bash", "/bootstrap/healthcheck.sh"], 0), ("--allow-sa", ["bash", "/bootstrap/sa-probe.sh"], 0),
            ("--subst", ["bash", "/bootstrap/healthcheck.sh"], 1), ("--allow-sa", ["bash", "/bootstrap/migrate.sh"], 1), ("--subst", ["bash", "/bootstrap/migrate.sh"], 1),
            ("--subst", ["bash", "-c", "x", "/bootstrap/init.sh"], 1), ("--subst", ["bash", "/x/bootstrap/init.sh"], 1), ("--subst", ["bash", "/bootstrap/migrate.sh", "/bootstrap/init.sh"], 1),
            ("--subst", ["env", "bash", "/bootstrap/init.sh"], 1), ("--subst", ["sh", "/bootstrap/init.sh"], 1), ("--subst", [], 1), ("--subst", ["bash", "/bootstrap/init.sh", "extra"], 1), ("--allow-sa", ["bash", "/bootstrap/sa-probe.sh.evil"], 1)]
    for fl_, fields_, want_ in CALL:
        # the verdict is a function of caller.sh's BYTES and the arguments (the script reads no other file): memoised per process, so a --batch run launches bash once per distinct caller.sh, not once per copy
        ck_ = ("caller", _bytes(M + "/bootstrap/caller.sh"), fl_, tuple(fields_))
        if ck_ not in _MEMO:
            try: _MEMO[ck_] = subprocess.run(["bash", "-c", '. "$1"; shift; caller_ok "$@"', "x", M + "/bootstrap/caller.sh", fl_] + fields_, capture_output=True, timeout=20).returncode
            except Exception: _MEMO[ck_] = -1
        got_ = _MEMO[ck_]
        if (got_ != 0) != bool(want_): fail("RUNNER", "caller.sh: caller_ok %s %s must %s (it %s)" % (fl_, fields_, "refuse" if want_ else "accept", "accepted" if got_ == 0 else "refused"))
    # no inheritable switch exists any more: the string SQLSH_ may not appear anywhere in the unit once quotes and backslashes are removed (O1/O2/O5 splits)
    for rel in sorted(present):
        if rel.endswith((".sh", ".yml", ".sql", ".md", ".py", "Makefile", ".example")) and re.search(r"(?i)sqlsh_", re.sub(r"[\"'\\]", "", rd(M + "/" + rel))): fail("RUNNER", "%s: SQLSH_ environment switches do not exist; opt-outs are caller-checked flags" % rel)
    for rel in sorted(f for f in present if f.endswith(".sh")):
        tn = re.sub(r"[\"'\\]", "", code(rd(M + "/" + rel)))
        if re.search(r"--subst|--allow-sa", tn) and rel not in ("bootstrap/sql.sh", "bootstrap/caller.sh", "bootstrap/init.sh", "bootstrap/healthcheck.sh", "bootstrap/sa-probe.sh"): fail("RUNNER", "%s: only init.sh, healthcheck.sh and sa-probe.sh may pass --subst/--allow-sa" % rel)
        if rel in ("bootstrap/healthcheck.sh", "bootstrap/sa-probe.sh") and "--subst" in tn: fail("RUNNER", "%s may not pass --subst" % rel)
    for l_ in code(rd(M + "/bootstrap/init.sh")).split("\n"):
        if "--subst" in l_ and not re.search(r"/bootstrap/(05-admin|10-server|30-roles)\.sql", l_): fail("RUNNER", "init.sh: variable substitution is allowed only for the three bootstrap SQL files")
        if "--allow-sa" in l_ and "/bootstrap/05-admin.sql" not in l_: fail("SA-DISABLED", "init.sh: --allow-sa is allowed only for the 05-admin.sql call")
    if not re.search(r"(?m)^\s*sq (--subst )?ops_admin -i /bootstrap/10-server\.sql", ini): fail("SA-DISABLED", "init.sh must run 10-server.sql as ops_admin")

    # ---------- GOVERNOR: the one server-side limit on a user's queries (Resource Governor) ----------
    if not re.search(r"(?m)^\s*sq ops_admin -d master -i /bootstrap/12-governor\.sql", code(rd(M + "/bootstrap/init.sh"))): fail("GOVERNOR", "init.sh must run 12-governor.sql as ops_admin in master")
    GOV = [r"DECLARE @rg int = CASE WHEN CAST ?\(SERVERPROPERTY ?\(N'EngineEdition'\) AS int\) = 3 THEN 1 ELSE 0 END",
           r"IF @rg = 1 ALTER RESOURCE GOVERNOR WITH \(CLASSIFIER_FUNCTION = NULL\)", r"IF @rg = 1 ALTER RESOURCE GOVERNOR RECONFIGURE",
           r"IF @rg = 1 AND OBJECT_ID ?\(N'dbo\.fn_rg_classifier', N'FN'\) IS NOT NULL DROP FUNCTION dbo\.fn_rg_classifier",
           r"IF @rg = 1 AND NOT EXISTS \(SELECT 1 FROM sys\.resource_governor_workload_groups WHERE name = N'g_app'\) CREATE WORKLOAD GROUP g_app USING \[?default\]?",
           r"IF @rg = 1 ALTER WORKLOAD GROUP g_app WITH \(REQUEST_MAX_CPU_TIME_SEC = 30, REQUEST_MEMORY_GRANT_TIMEOUT_SEC = 10, MAX_DOP = 4\)",
           r"IF @rg = 1 EXEC \(N'CREATE FUNCTION dbo\.fn_rg_classifier\(\) RETURNS sysname WITH SCHEMABINDING AS BEGIN DECLARE @g sysname = N''default''; IF SUSER_SNAME\(\) IN \(N''app_rw'', N''app_ro''\) SET @g = N''g_app''; RETURN @g; END'\)",
           r"IF @rg = 1 ALTER RESOURCE GOVERNOR WITH \(CLASSIFIER_FUNCTION = dbo\.fn_rg_classifier\)", r"IF @rg = 1 ALTER RESOURCE GOVERNOR RECONFIGURE",
           r"IF @rg = 0 PRINT N'resource governor is unavailable in this edition: no server-side CPU limit'"]
    g12 = stmts("bootstrap/12-governor.sql")
    if len(g12) != len(GOV) or not all(re.fullmatch(p_, st_, re.I) for p_, st_ in zip(GOV, g12)):
        bad_ = [st_[:90] for st_ in g12 if not any(re.fullmatch(p_, st_, re.I) for p_ in GOV)]
        fail("GOVERNOR", "12-governor.sql must be exactly the pinned statement list (edition guard on every statement, limits 30 s CPU / 10 s grant wait / DOP 4, schema-bound classifier in master, reconfigure last); %d statements, off-list: %s" % (len(g12), bad_ or "order or count"))
    CLASSIFIED, EXEMPT = {"app_rw", "app_ro"}, {"app_migrator", "app_backup", "monitor", "ops_admin", "mig_owner"}
    cl_names = {n_ for st_ in g12 if "CREATE FUNCTION" in st_ for n_ in re.findall(r"N''(\w+)''", st_.split(" IN (", 1)[-1].split(")", 1)[0])}
    if cl_names != CLASSIFIED: fail("GOVERNOR", "the classifier must map exactly %s to g_app (got %s): the migrator and the backup login stay exempt" % (sorted(CLASSIFIED), sorted(cl_names)))
    made_ = {m_ for f_ in sorted(x_ for x_ in present if x_.startswith("bootstrap/") and x_.endswith(".sql")) for st_ in stmts(f_) for m_ in re.findall(r"(?i)CREATE\s+(?:USER|LOGIN)\s+[\[\"]?(\w+)", st_)}
    if not made_: fail("GOVERNOR", "no CREATE USER / CREATE LOGIN found in any bootstrap SQL file: the user scan matched nothing, so it proves nothing")
    elif made_ != CLASSIFIED | EXEMPT: fail("GOVERNOR", "every application user must be classified or exempt on purpose: unclassified %s, expected but never created %s" % (sorted(made_ - CLASSIFIED - EXEMPT), sorted((CLASSIFIED | EXEMPT) - made_)))
    if re.search(r"(?i)DROP WORKLOAD GROUP|DISABLE|CAP_CPU|MAX_CPU_PERCENT", " ".join(g12)): fail("GOVERNOR", "12-governor.sql: drop/disable/cpu-cap statements are not on the allowlist")

    # ---------- database file spec and settings ----------
    s20 = stmts("bootstrap/20-database.sql")
    ALTER_REQ = {"ISOLATION": [r"ALTER DATABASE app SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE", r"ALTER DATABASE app SET ALLOW_SNAPSHOT_ISOLATION ON"],
                 "DBSETTINGS": [r"ALTER DATABASE app SET RECOVERY SIMPLE", r"ALTER DATABASE app SET AUTO_SHRINK OFF", r"ALTER DATABASE app SET AUTO_CLOSE OFF",
                                r"ALTER DATABASE app SET PAGE_VERIFY CHECKSUM", r"ALTER DATABASE app SET TRUSTWORTHY OFF"]}
    QS = re.compile(r"ALTER DATABASE app SET QUERY_STORE = ON ?\(OPERATION_MODE = READ_WRITE, QUERY_CAPTURE_MODE = (AUTO|ALL), MAX_STORAGE_SIZE_MB = (\d+), CLEANUP_POLICY = \(STALE_QUERY_THRESHOLD_DAYS = (\d+)\)\)", re.I)
    FILE = re.compile(r"\(NAME = (\w+), FILENAME = N'(/var/opt/mssql/data/[\w.]+)', SIZE = (\d+) ?MB, MAXSIZE = (\d+) ?MB, FILEGROWTH = (\d+) ?MB\)", re.I)
    seen_alter = {k: set() for k in ALTER_REQ}; qs_ok = created = 0
    for st in s20:
        u = st.strip()
        if u.upper().startswith("IF DB_ID"):
            created += 1
            if not re.search(r"CREATE DATABASE app CONTAINMENT = PARTIAL ON PRIMARY ", u, re.I): fail("DB-FILES", "CREATE DATABASE app must say CONTAINMENT = PARTIAL (contained users, restorable anywhere)")
            specs = FILE.findall(u)
            if len(specs) != 2 or u.upper().count("FILENAME") != 2: fail("DB-FILES", "CREATE DATABASE must declare exactly one data and one log file, each with NAME, FILENAME, SIZE, MAXSIZE and FILEGROWTH in MB (a percentage or an omitted value is refused)")
            for nm, fn, sz, mx, gr in specs:
                if not (64 <= int(sz) <= int(mx) and 16 <= int(gr) <= 1024): fail("DB-FILES", "file %s: SIZE >= 64MB, SIZE <= MAXSIZE, FILEGROWTH 16..1024MB" % nm)
            continue
        hit = False
        for k, lst in ALTER_REQ.items():
            for p in lst:
                if re.fullmatch(p, u, re.I): seen_alter[k].add(p); hit = True
        m = QS.fullmatch(u)
        if m:
            hit = True; qs_ok += 1
            if not (16 <= int(m.group(2)) <= 10240 and 1 <= int(m.group(3)) <= 365): fail("DBSETTINGS", "Query Store MAX_STORAGE_SIZE_MB 16..10240 and STALE_QUERY_THRESHOLD_DAYS 1..365")
        if not hit: fail("DBSETTINGS", "20-database.sql statement is not on the allowlist: %s" % u[:80])
    if created != 1: fail("DB-FILES", "20-database.sql must contain exactly one guarded CREATE DATABASE (found %d)" % created)
    for k, lst in ALTER_REQ.items():
        for p in lst:
            if p not in seen_alter[k]: fail(k, "20-database.sql lacks: %s" % p.replace("\\", ""))
    if qs_ok != 1: fail("DBSETTINGS", "Query Store must be turned ON exactly once with OPERATION_MODE = READ_WRITE")
    REQ_TABLE = {"db.is_read_committed_snapshot_on": "1", "db.snapshot_isolation_state": "1", "db.is_query_store_on": "1", "db.is_auto_shrink_on": "0", "db.is_auto_close_on": "0",
                 "db.is_trustworthy_on": "0", "db.page_verify_option_desc": "CHECKSUM", "db.containment_desc": "PARTIAL", "db.recovery_model_desc": "SIMPLE",
                 "cfg.contained database authentication": "1", "cfg.xp_cmdshell": "0", "login.sa.is_disabled": "1"}
    tbl = lock(M + "/conf/settings.table")
    for k, v in REQ_TABLE.items():
        if tbl.get(k) != v: fail("DBSETTINGS" if not k.startswith("db.is_read") and k != "db.snapshot_isolation_state" else "ISOLATION", "settings.table %s must be %s (got %r)" % (k, v, tbl.get(k)))
    for k in tbl:
        if k not in REQ_TABLE: fail("DBSETTINGS", "settings.table has an unknown row %s" % k)

    # ---------- migrations: ONE classifier ----------
    if MP is not None:
        try:
            fs, names = MP.classify_dir(M + "/migrations")
            if not names: fail("MIGRATION", "the classifier returned no migration at all (an empty set is not a verdict)")
            fs += MP.classify_ledger(sqltxt("bootstrap/ledger.sql"), "bootstrap/ledger.sql")
            for r, m_ in fs: fail(r, m_)
            for rel in present:
                if rel.startswith("queries/") or rel.startswith("bootstrap/") and rel.endswith(".sql") or rel.startswith("observability/") and rel.endswith(".sql"):
                    toks = MP.tokenize(sqltxt(rel))
                    if MP.nolock_findings(toks): fail("NOLOCK", "%s: NOLOCK / READUNCOMMITTED / READ UNCOMMITTED" % rel)
                    if rel.startswith("queries/") and MP.star_findings(toks): fail("VIEW-STAR", "%s: SELECT * in a query file" % rel)
        except Exception as e: fail("MIGRATION", "classifier crashed: %r" % e)

    # ---------- COMPOSE wrapper: lib.sh dc is the only `docker compose`; proved with a fake docker ----------
    HIT = re.compile(r"docker(\s|-)+compose|docker\s+(--?\w[\w=-]*\s+)*compose")
    for rel in sorted(f for f in present if f.endswith(".sh")) + [r for r in ("scripts/sqlserver-live.sh",) if os.path.isfile(R + "/" + r)]:
        t = code(rd((M + "/" + rel) if rel in present else (R + "/" + rel)))
        if rel != "bootstrap/lib.sh" and HIT.search(t): fail("COMPOSE", "%s calls docker compose directly (only lib.sh dc() may)" % rel)
    # dc()'s argv is a function of lib.sh's BYTES (it reads compose.yml's PATH only, never its content): memoised per process like caller_ok above
    dk_ = ("dc", _bytes(M + "/bootstrap/lib.sh"))
    if dk_ not in _MEMO:
        with tempfile.TemporaryDirectory() as tdir:
            fake = tdir + "/bin"; os.makedirs(fake)
            open(fake + "/docker", "w").write('#!/bin/sh\nprintf "%s\\n" "$@" > "$FAKE_LOG"\nenv | grep -E "^COMPOSE_|^DOCKER_HOST|^DOCKER_CONTEXT" >> "$FAKE_LOG"\n')
            os.chmod(fake + "/docker", 0o755)
            open(tdir + "/.env", "w").write("COMPOSE_FILE=/evil.yml\n"); logf = tdir + "/log"
            env = {"PATH": fake + ":/usr/bin:/bin", "FAKE_LOG": logf, "COMPOSE_FILE": "/evil.yml", "COMPOSE_PROFILES": "x", "DOCKER_HOST": "tcp://evil:1", "HOME": tdir}
            try:
                subprocess.run(["bash", "-c", '. "$1"; dc proj up -d', "x", M + "/bootstrap/lib.sh"], env=env, cwd=tdir, capture_output=True, timeout=20)
                _MEMO[dk_] = (rd(logf) if os.path.isfile(logf) else "", None)
            except Exception as e: _MEMO[dk_] = ("", e)
    out, err_ = _MEMO[dk_]
    if err_ is not None: fail("COMPOSE", "dc() did not run: %r" % err_)
    if True:
        lines = out.split("\n")
        if "--env-file" not in lines or lines[lines.index("--env-file") + 1:][:1] != ["/dev/null"] or lines.count("-f") != 1 or any(x.startswith(("COMPOSE_", "DOCKER_HOST", "DOCKER_CONTEXT")) for x in lines):
            fail("COMPOSE", "dc() must pass --env-file /dev/null, exactly one explicit -f, and clear COMPOSE_*/DOCKER_HOST from the caller (hostile env leaked or flags missing)")

    # ---------- RUNNER / BACKUP ----------
    mg = code(rd(M + "/bootstrap/migrate.sh"))
    for tok in ("sp_getapplock", "N'Exclusive'", "N'Transaction'", "SET XACT_ABORT ON", "verdict=/verdict/verdict", "migration_policy.py", "differs from the bytes the policy accepted", "does not list exactly the migration files", "sha256sum", "ALREADY-APPLIED", "migrations.ledger", "REFUSE:", 'sql.sh" app_migrator', "changed after it was applied", "COMMIT TRANSACTION"):
        if tok not in mg: fail("RUNNER", "migrate.sh must keep %s" % tok)
    if not re.search(r"SUBST=\(-x\); \[ \"\$subst\" = 1 \] && SUBST=\(\)", sqlsh) or '${SUBST[@]+"${SUBST[@]}"}' not in sqlsh: fail("RUNNER", "sql.sh must pass -x (no variable substitution) unless --subst from init.sh")
    if any(re.search(r"(echo|printf|cat)\b[^\n]*\$\{?out\b", l_) and "grep -o" not in l_ for l_ in code(mg).split("\n")): fail("RUNNER", "migrate.sh echoes the server's error text (it can quote file contents)")
    if "grep -qE" not in mg or "$(|!!" not in mg.replace("\\$\\(", "$("): fail("RUNNER", "migrate.sh must refuse client directives before running a file")
    if "MIGRATE_POLICY_RECEIPT" in mg or "MIGRATE_POLICY_RECEIPT" in rd(M + "/compose.yml"): fail("RUNNER", "MIGRATE_POLICY_RECEIPT is gone: the runner trusts the verdict volume the policy service writes, never an environment variable")
    gate_at, first_sql = mg.find("the verdict does not list exactly"), mg.find("sql.sh\" app_migrator")
    if not 0 <= gate_at < first_sql or mg.find("no verdict at") < 0 or mg.find("no verdict at") > first_sql: fail("RUNNER", "the verdict checks must come before the first database session (sql.sh app_migrator)")
    if mg.count('= "${vsums[$k]}"') < 2: fail("RUNNER", "migrate.sh must verify every file against the verdict twice: up front and again right before sending it")
    cw_ = re.search(r"cw='([^']*)'", mg)
    if MP is None or not cw_ or cw_.group(1) != "|".join(getattr(MP, "CLIENT_WORDS", ())): fail("RUNNER", "migrate.sh's cw= list must equal migration_policy.CLIENT_WORDS (the client's colon-less commands)")
    if re.search(r"sql\.sh\"? (ops_admin|sa|app_rw)", mg): fail("RUNNER", "migrate.sh may only act as app_migrator")
    if mg.count("INSERT INTO migrations.ledger") != 1 or "COMMIT TRANSACTION" not in mg or mg.index("INSERT INTO migrations.ledger") > mg.index("COMMIT TRANSACTION"): fail("RUNNER", "the ledger row must be inserted before COMMIT in the same transaction as the file")
    bk = code(rd(M + "/bootstrap/backup.sh"))
    if "WITH CHECKSUM, COMPRESSION" not in bk or "sql.sh app_backup" not in bk or re.search(r"sql\.sh (ops_admin|sa)", bk): fail("BACKUP", "backup.sh must run BACKUP DATABASE ... WITH CHECKSUM, COMPRESSION as app_backup only")

    # ---------- PROBE / LIVE-WAITS ----------
    live = rd(R + "/scripts/sqlserver-live.sh") if os.path.isfile(R + "/scripts/sqlserver-live.sh") else ""
    mut = rd(R + "/scripts/tests/sqlserver-live-mutants.sh") if os.path.isfile(R + "/scripts/tests/sqlserver-live-mutants.sh") else ""
    PROBES = ["resource governor is enabled with the classifier", "an app login session lands in g_app", "the migrator session stays in default", "trace flag 2422 is on", "sa is disabled", "ops_admin is the only sysadmin", "grants equal the pinned table", "settings.table read back", "app_rw cannot create a table", "app_rw cannot touch the ledger",
              "app_ro cannot write", "app_migrator cannot drop or alter the ledger", "login verifies the certificate", "every session is encrypted", "TLS 1.1 is refused", "backup restore drill",
              "two migrators", "migration failing halfway", "weird password", "monitor cannot read application data", "monitor's msdb grant", "a dbo-owned app view over migrations.ledger", "an edited, already applied migration"]
    if live or R.endswith("") and os.path.isdir(R + "/scripts"):
        for p_ in PROBES:
            if '"%s' % p_ not in live: fail("PROBE", "sqlserver-live.sh lacks the probe: %s" % p_)
        if len(re.findall(r'(?m)^mutant "', mut)) < 8: fail("PROBE", "sqlserver-live-mutants.sh must hold at least eight live mutants (found %d)" % len(re.findall(r'(?m)^mutant "', mut)))
        if len(re.findall(r'(?m)^mutant "', mut)) != len(re.findall(r'(?m)^mutant "[^"]+" "[^"]+" ', mut)): fail("PROBE", "every live mutant must name the observation it expects: mutant \"name\" \"expected FAIL text\" sub ...")
        for l_ in re.findall(r'(?m)^mutant "[^"]+" "[^"]+" (.*)$', mut):
            if not l_.startswith("sub "): fail("PROBE", "a live mutant must be an anchored `sub` of the unit: %s" % l_[:50])
        for nm_, t_ in (("sqlserver-live.sh", live), ("sqlserver-live-mutants.sh", mut)):
            tl = code(t_).split("\n")
            for i, l_ in enumerate(tl):
                if re.search(r"(^|[\s;])(until|sleep)\b|(^|[\s;])while\b(?!.*\bread\b)", l_) and "DEADLINE" not in "\n".join(tl[i:i + 4]): fail("LIVE-WAITS", "%s: a wait without a DEADLINE: %s" % (nm_, l_.strip()[:60]))
        if live and (not re.search(r"(?m)^DC\(\) \{ timeout \d+ ", live) or "--wait-timeout" not in live or "DEADLINE" not in live): fail("LIVE-WAITS", "sqlserver-live.sh: DC() must go through `timeout N`, `up` needs --wait-timeout, and a DEADLINE must exist")
        if live and "sqlsrv" not in live and "PROJ=" not in live: fail("LIVE-WAITS", "the live script must use its own compose project")
        if live:   # the licence gate refuses BEFORE anything else: first statement after the shell options, so a run without the opt-in creates nothing, installs no trap and runs no program
            cl_ = [l_ for l_ in code(live).split("\n") if l_.strip()]
            gi_ = [i for i, l_ in enumerate(cl_) if l_.startswith('[ "${ACCEPT_EULA:-}" = Y ] || ')]
            if len(gi_) != 1 or gi_[0] < 1 or cl_[gi_[0] - 1].strip() != "set -uo pipefail" or not cl_[gi_[0]].rstrip().endswith("exit 1; }"): fail("LIVE-GATE", "sqlserver-live.sh: the ACCEPT_EULA=Y gate must be the first statement after `set -uo pipefail` (one line, column 0, ending in exit 1)")

    # ---------- OWNER: the ledger schema has its own loginless owner (no ownership chain from app views) ----------
    ld_ = code_sql = rd(M + "/bootstrap/ledger.sql"); r30_ = rd(M + "/bootstrap/30-roles.sql")
    if not re.search(r"CREATE USER mig_owner WITHOUT LOGIN", ld_) or not re.search(r"CREATE SCHEMA migrations AUTHORIZATION mig_owner", ld_) or "ALTER AUTHORIZATION ON SCHEMA::migrations TO mig_owner" not in ld_:
        fail("OWNER", "ledger.sql: schema migrations must be owned by mig_owner, a user WITHOUT LOGIN (a dbo-owned view over it would chain ownership)")
    if re.search(r"(?i)schema\s+migrations\s+authorization\s+dbo", ld_) or re.search(r"(?i)schema::migrations\s+to\s+(?!mig_owner)", ld_): fail("OWNER", "ledger.sql: the migrations schema may not be owned by dbo or anyone but mig_owner")
    if re.search(r"(?i)mig_owner", r30_) or re.search(r"(?i)impersonate|execute as|alter authorization", r30_): fail("OWNER", "30-roles.sql: nobody may be granted, impersonate or take over mig_owner")
    if not re.search(r"(?i)SELECT\s*,?\s*INSERT\s+ON\s+(OBJECT::)?migrations\.ledger|SELECT, INSERT ON migrations\.ledger", r30_.replace("\n", " ")) and "migrations.ledger" not in r30_: fail("OWNER", "30-roles.sql must grant r_migrator only SELECT and INSERT on migrations.ledger")

    # ---------- observability: pinned images, overlay hardening, metrics contract, alerts, runbook ----------
    O = M + "/observability"
    ol = lock(O + "/image.lock")
    for k_ in ("prometheus", "exporter"):
        if not ol.get(k_ + ".image") or ol.get(k_ + ".tag", "latest") in ("latest", "") or not DIG.match(ol.get(k_ + ".digest", "")): fail("IMAGE-PIN", "observability/image.lock needs %s image, a non-latest tag and a sha256 digest" % k_)
    try:
        if (datetime.date.today() - datetime.date.fromisoformat(ol["verified_utc"])).days > 365: fail("STALE", "observability/image.lock verified_utc is over 365 days old")
    except Exception: fail("STALE", "observability/image.lock has no valid verified_utc")
    ob = rd(M + "/compose.observability.yml")
    try: oy = yaml_load(ob)
    except Exception as e: oy = {}; fail("COMPOSE", "compose.observability.yml does not parse: %s" % e)
    osv = (oy.get("services") or {}) if isinstance(oy, dict) else {}
    if set(osv) != {"exporter", "prometheus"}: fail("COMPOSE", "compose.observability.yml must define exactly the exporter and prometheus services")
    for n_, d_ in osv.items():
        img = str(d_.get("image", "")); k_ = n_
        if "@" + ol.get(k_ + ".digest", "!") not in img or not img.startswith(ol.get(k_ + ".image", "!") + ":" + ol.get(k_ + ".tag", "!")): fail("IMAGE-PIN", "overlay %s image must equal observability/image.lock (image:tag@digest)" % n_)
        if d_.get("network_mode") != "service:sqlserver": fail("PORTS", "overlay %s must share the server's network namespace (nothing published)" % n_)
        if "ports" in d_: fail("PORTS", "overlay %s publishes a port" % n_)
        if d_.get("read_only") is not True or d_.get("cap_drop") != ["ALL"] or "no-new-privileges:true" not in (d_.get("security_opt") or []) or str(d_.get("user", "")) in ("", "0", "0:0", "root"): fail("HARDENING", "overlay %s must be read_only, cap_drop ALL, no-new-privileges and non-root" % n_)
        for lim in ("cpus", "mem_limit", "pids_limit"):
            if lim not in d_: fail("HARDENING", "overlay %s lacks %s" % (n_, lim))
    if re.search(r"(?i)(password|MSSQL_|SQLCMDPASSWORD)", re.sub(r"(?m)^\s*#.*$", "", ob).replace("mssql_exporter_config", "").replace("mssql_ca", "")): fail("SECRETS", "compose.observability.yml carries a password or credential variable (the DSN lives in the mssql_exporter_config secret file)")
    ti_ = rd(M + "/bootstrap/tls-init.sh")
    if "mssql_exporter_config" not in ti_ or "TrustServerCertificate=false" not in ti_ or "encrypt=true" not in ti_: fail("TLS", "tls-init.sh must write mssql_exporter_config with encrypt=true and TrustServerCertificate=false")
    col = rd(O + "/mssql.collector.yml"); defined = set(re.findall(r"(?m)^\s*-\s*metric_name:\s*(\w+)", col))
    rules = rd(O + "/alerts/mssql.rules.yml"); tests = rd(O + "/alerts/mssql.rules.test.yml"); rb = rd(O + "/RUNBOOK.md")
    for blk in re.split(r"(?m)^\s*-\s*metric_name:\s*", col)[1:]:
        mname = blk.split()[0]; mq = re.search(r"(?ms)^\s*query:\s*\|\n(.*)\Z", blk); qtoks = MP.scan(mq.group(1))[0] if mq else []
        for ti_, tk in enumerate(qtoks):
            if tk[0] == "w" and tk[1].lower() == "msdb":
                seq_ = [x[1].lower() for x in qtoks[ti_:ti_ + 5]]
                if mname == "mssql_backup_age_hours" and seq_ == ["msdb", ".", "dbo", ".", "backupset"]: continue
                fail("METRICS", "mssql.collector.yml: %s reads msdb outside the one pinned exception (msdb.dbo.backupset in mssql_backup_age_hours)" % mname); break
            if tk[0] == "w" and (tk[1].upper() in MP.FORBIDDEN or tk[1].lower().startswith(("xp_", "sp_")) or tk[1].lower() in ("master", "tempdb", "model")): fail("METRICS", "mssql.collector.yml: a query uses %s (read-only SELECTs over sys.* views only)" % tk[1]); break
            if tk[0] == "p" and tk[1] == ";": fail("METRICS", "mssql.collector.yml: a query holds a second statement"); break
    if len(re.findall(r"(?m)^\s*query:", col)) != len(defined): fail("METRICS", "mssql.collector.yml: every metric needs exactly one query")
    req = {}
    for l_ in rd(O + "/required-metrics.txt").splitlines():
        if l_.strip() and not l_.lstrip().startswith("#"): req[l_.split("#")[0].split()[0]] = "dashboard-only" in l_
    for mt in req:
        if mt != "up" and mt not in defined: fail("METRICS", "required metric %s is not defined by mssql.collector.yml" % mt)
    for mt in defined:
        if mt not in req: fail("METRICS", "collector metric %s is not listed in required-metrics.txt" % mt)
    blocks = re.split(r"^\s*-\s*alert:\s*", rules, flags=re.M)[1:]
    anchors = set(re.sub(r"[^a-z0-9 -]", "", h_.strip().lower()).replace(" ", "-") for h_ in re.findall(r"^#+\s+(.*)$", rb, re.M))
    used = set(); names = []
    MET = re.compile(r"\b(mssql_\w+|up)\b(?!\s*\()")
    for b_ in blocks:
        name = b_.split()[0]; names.append(name)
        ex = re.findall(r"^\s*expr:\s*(.*)$", b_, re.M)
        if len(ex) != 1 or ex[0].strip() in ("", "|", ">"): fail("METRICS", "%s: expr must be one line" % name); continue
        for mt in MET.findall(re.sub(r'"[^"]*"', "", ex[0])):
            used.add(mt)
            if mt not in req: fail("METRICS", "%s uses %s which is not in required-metrics.txt" % (name, mt))
        if name == "MssqlBackupStale":
            ea_ = re.sub(r"\s#.*$", "", re.sub(r'"[^"]*"', "", ex[0]))  # no strings, no YAML `#` comment: a commented-out arm is not an arm
            am_ = re.search(r"\bor\s+absent\(\s*mssql_backup_age_hours\b", ea_)
            if not am_ or re.search(r"\bunless\b", ea_[am_.start():]): fail("ALERT-ABSENT", "MssqlBackupStale: expr must keep an `or absent(mssql_backup_age_hours...)` arm with no `unless` after it (a missing backup series must fire; only promtool, which needs Docker, would otherwise notice)")
        for a_ in ("severity", "summary", "description", "runbook"):
            if not re.search(r"^\s*%s:\s*\S" % a_, b_, re.M): fail("ALERT-TEST", "%s lacks the %s annotation/label" % (name, a_))
        rbk = re.search(r"runbook:\s*\"?[^\"#\s]*#([a-z0-9-]+)", b_)
        if not rbk or rbk.group(1) not in anchors: fail("RUNBOOK", "%s: runbook anchor is not a heading of RUNBOOK.md" % name)
    for mt, dash in req.items():
        if mt not in used and not dash: fail("METRICS", "%s is used by no alert and is not marked dashboard-only" % mt)
    ps = rd(O + "/prometheus.yml")
    if "localhost:9399" not in ps or "mssql.rules.yml" not in ps: fail("METRICS", "prometheus.yml must scrape the exporter on localhost:9399 and load mssql.rules.yml")
    def alert_cases(src):
        """(alertname, state) per alert_rule_test item, keys in any order; state is quiet (`[]`, `[ ]`, comment cut first), fire (a non-empty flow
        list, or a block list under the key, also with a comment on the key line) or undecl (omitted key, bare key, null, ~: the pinned rule tool
        reads all of them like `[]`, the module wants the case stated). Guards honest drift, not an evasive author."""
        tl = []
        for x in src.splitlines():
            if x.strip() and not x.lstrip().startswith("#"):
                t = re.sub(r"(^|\s)#.*", "", x).strip()
                if t: tl.append((len(x) - len(x.lstrip()), t))
        out, i = [], 0
        while i < len(tl):
            if tl[i][1] != "alert_rule_test:" or i + 1 >= len(tl) or not re.match(r"-(\s|$)", tl[i + 1][1]):
                i += 1; continue
            ii, k, items = tl[i + 1][0], i + 1, []
            while k < len(tl):
                ind, tx = tl[k]
                dash = re.match(r"-(\s|$)", tx) is not None
                if ind < ii or (ind == ii and not dash): break
                if ind == ii and dash: items.append([])
                items[-1].append(k); k += 1
            for it in items:
                name, state, kc = None, "undecl", ii + 2
                for k2 in it:
                    ind, tx = tl[k2]
                    if k2 == it[0]:
                        m = re.match(r"-\s*", tx); kc = ii + m.end(); tx, ind = tx[m.end():], kc
                    if ind != kc: continue
                    m = re.fullmatch(r"alertname:\s*(\S+)", tx)
                    if m: name = m.group(1).strip("\"'")
                    if tx.startswith("exp_alerts:"):
                        rest = tx[len("exp_alerts:"):].strip()
                        nxt = tl[k2 + 1] if k2 + 1 < len(tl) else (0, "")
                        if re.fullmatch(r"\[\s*\]", rest): state = "quiet"
                        elif rest.startswith("["): state = "fire"
                        elif rest == "" and re.match(r"-(\s|$)", nxt[1]) and nxt[0] >= kc: state = "fire"
                        else: state = "undecl"
                if name is not None: out.append((name, state))
            i = k
        return out
    ac_ = alert_cases(tests)
    cases = [(an_, st_ == "quiet") for an_, st_ in ac_ if st_ != "undecl"]
    for an_ in sorted({an_ for an_, st_ in ac_ if st_ == "undecl"}): fail("ALERT-TEST", "the alert_rule_test for %s has no exp_alerts value in mssql.rules.test.yml (omitted, bare, null and ~ all read as []): add `exp_alerts: []` (a quiet case) or `exp_alerts:` with the expected alerts (a firing case)" % an_)
    try:  # a firing exp_alerts entry must carry the rule's severity in exp_labels (structured parse, any key order or quoting)
        sev_ = {}
        for g_ in (yaml_load(rules).get("groups") or []):
            for r_ in (g_.get("rules") or []):
                if isinstance(r_, dict) and "alert" in r_: sev_[r_["alert"]] = (r_.get("labels") or {}).get("severity")
        for t_ in (yaml_load(tests).get("tests") or []):
            for c_ in ((t_ or {}).get("alert_rule_test") or []):
                ea_l = c_.get("exp_alerts") if isinstance(c_, dict) else None
                if not isinstance(ea_l, list): continue
                for e_ in ea_l:
                    if c_.get("alertname") not in sev_: fail("ALERT-TEST", "exp_alerts names an alert with no rule: %s" % c_.get("alertname")); continue
                    got_ = (e_.get("exp_labels") or {}).get("severity") if isinstance(e_, dict) and isinstance(e_.get("exp_labels") or {}, dict) else None
                    if got_ != sev_.get(c_.get("alertname")): fail("ALERT-TEST", "%s: a firing exp_alerts entry does not carry the rule's severity in exp_labels (%r, the rule says %r)" % (c_.get("alertname"), got_, sev_.get(c_.get("alertname"))))
    except (YErr, AttributeError, TypeError) as e_: fail("ALERT-TEST", "mssql.rules(.test).yml is outside the supported YAML subset or malformed: %s" % e_)
    for n_ in names:
        if not any(a_ == n_ and not qq for a_, qq in cases): fail("ALERT-TEST", "%s has no test where it fires" % n_)
        if not any(a_ == n_ and qq for a_, qq in cases): fail("ALERT-TEST", "%s has no test where it stays quiet" % n_)
    if not names: fail("ALERT-TEST", "no alerts")
    for need_ in ("MssqlDown", "MssqlUnencryptedConnections", "MssqlBlocking", "MssqlLogSpaceHigh", "MssqlBackupStale", "MssqlFailedLogins"):
        if need_ not in names: fail("ALERT-TEST", "alert %s is required" % need_)
    for h_ in ("read_committed_snapshot", "head blocker", "log_reuse_wait_desc"):
        if h_ not in rb.lower(): fail("RUNBOOK", "RUNBOOK.md must cover %s" % h_)

    # ---------- DOCS / CLIENT ----------
    rm = rd(M + "/README.md")
    h1_ = re.findall(r"(?m)^## (.*)$", rm)
    first_ = rm.split("\n## ")[1].split("\n## ")[0].lower() if "\n## " in rm else ""
    if not h1_ or not h1_[0].lower().startswith("licence") or not all(t_ in first_ for t_ in ("proprietary", "development and test", "accept", "production", "terms")): fail("DOCS", "README.md: the FIRST section must be the licence statement (proprietary engine, Developer edition for development and test only, the runner accepts the vendor's terms, what to change for production)")
    if not re.search(r"(?i)the live lane has never been executed; it is owner-run; hermetic acceptance only", first_): fail("DOCS", "README.md first section must say: the live lane has never been executed; it is owner-run; hermetic acceptance only")
    for tok in ("Query time limits", "no server-side per-login statement timeout", "REQUEST_MAX_CPU_TIME_SEC", "trace flag 2422", "LOCK_TIMEOUT", "logon trigger", "command timeout", "query governor cost limit", "Enterprise", "Standard, Web and Express have no Resource Governor", "five seconds", "does not bind in this module"):
        if tok.lower() not in re.sub(r"(?s)<!--.*?-->", "", rm).lower(): fail("DOCS", "README.md (outside HTML comments) must document the query limits: %s" % tok)
    pr = rd(M + "/PRACTICES.md")
    for tok in ("Developer", "not licensed for production", "ACCEPT_EULA", "READ_COMMITTED_SNAPSHOT", "contained", "Query Store", "TLS 1.2", "health-queries.sql", "PRACTICES.md", "backup", "clustered", "XACT_ABORT", "sa"):
        if tok.lower() not in rm.lower(): fail("DOCS", "README.md must document: %s" % tok)
    for tok in ("READ_COMMITTED_SNAPSHOT", "contained", "Query Store", "TLS", "NOLOCK", "XACT_ABORT", "filegrowth", "auto-shrink"):
        if tok.lower() not in pr.lower(): fail("DOCS", "PRACTICES.md must explain: %s" % tok)
    if "encrypt=true" not in rm.lower().replace("encrypt=true", "encrypt=true") or "trustservercertificate=false" not in rm.lower(): fail("CLIENT", "README.md client guidance must require Encrypt=True;TrustServerCertificate=False")
    if re.search(r"(?i)trustservercertificate\s*[=:]\s*(true|yes|1)\b", rm + pr) or re.search(r"(?i)\bencrypt\s*[=:]\s*(false|no|0|disable|optional)\b", rm + pr): fail("CLIENT", "docs must never suggest TrustServerCertificate=True")

    print("\n".join(fails)); print("FAIL %d" % len(fails)); sys.exit(1 if fails else 0)
import contextlib, io
if sys.argv[1] == "--batch":
    # --batch FILE: lines "ROOT<TAB>MANIFEST<TAB>ONLY"; one process checks them all (the selftest's speed path). Output per root: "### ROOT rc" then the check's lines.
    for ln_ in open(sys.argv[2]):
        root_, man_, only_ = ln_.rstrip("\n").split("\t"); buf_ = io.StringIO(); rc_ = 0
        with contextlib.redirect_stdout(buf_):
            try: _main(root_, man_ == "1", only_)
            except SystemExit as e_: rc_ = e_.code
            except Exception as x_: rc_ = 99; print("FAIL CHECK-CRASH: %r" % x_)
        print("### %s %s" % (root_, rc_)); print(buf_.getvalue(), end="")
else:
    _main(sys.argv[1], sys.argv[2] == "1", sys.argv[3])
PY
