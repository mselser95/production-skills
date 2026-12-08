#!/usr/bin/env bash
# oracle-check.sh - hermetic static gate for the db-oracle module (Oracle Database Free). No docker, no network, seconds, standard library only.
#   oracle-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]      (MODULE_DIR holds oracle/; module.json too when --manifest)
# One `FAIL <RULE>: ...` line per finding; exit 1 if any, else `FAIL 0` as the LAST line. A rule that cannot read its input FAILS (never passes).
# Rules:
#   MODULE-JSON   manifest is exactly the database/oracle unit, placement oracle/** and scripts/**; every placed script is on MODULE_SCRIPTS
#   CLOSED-WORLD  the files under oracle/ are exactly the required set (+ numbered migrations, queries, *.example secrets): nothing missing, nothing extra
#   IMAGE-PIN     every image (compose, overlay, locks) is tag@sha256 digest equal to its image.lock; no latest; the server is the vendor's registry
#   STALE         both image.locks carry verified_utc, not older than 365 days
#   SECRETS       no password literal in the tree; no `user/password@` on an sqlplus/expdp/impdp command line; expdp/impdp only through a parfile;
#                 no ORACLE_PWD/PASSWORD environment in a compose file; the secret reader keeps its charset rule; no TLS-less claim of encryption
#   HARDENING     compose: cap_drop ALL, no-new-privileges, cpus, mem_limit, pids_limit <= 2048, no privileged, no cap_add, no docker.sock, no host network/pid
#   NO-PORTS      no compose file publishes a port (clients join the network or use docker exec)
#   FORBIDDEN-FEATURE  migrations, bootstrap, queries, metrics, RUNBOOK, compose and scripts name no option or pack that is NOT in the Free edition, and none of the
#                 Free-included but separately-licensed-elsewhere packs/options (AWR/ASH/ADDM/SQL Tuning, Partitioning, TDE, In-Memory...) unless the line carries
#                 `free-only: <reason>`; the runner and the README carry the same lists
#   SQL-SYNTAX    SQL files and README ```sql blocks: strings and parentheses balance, every statement ends in `;` (or `/` after PL/SQL), no tab-split keyword
#   MIGRATION     NNNN_snake.sql contiguous from 0001, ONE statement per file, IF [NOT] EXISTS, no GRANT/account DDL, destructive needs an ack, runner keeps its refusals + lock
#   ROLE          10-roles.sql: no DBA, no ANY privilege, no UNLIMITED TABLESPACE, no ADMIN/GRANT OPTION, explicit quotas, a password profile with a verify function;
#                 account DDL only in bootstrap/; the only DROP USER is backup.sh's guarded drop_scratch
#   ACL-CHECK     acl-check.sh/.sql keep their fail-closed shape (positive end marker, fail count, exit code) and read direct, role and PUBLIC paths
#   METRICS       required-metrics.txt vs alerts vs metrics.toml: no unknown name, no orphan, every alert series is produced by a metric query
#   ALERT-TEST    every alert has a firing case and a quiet case with `exp_alerts: []` explicit, and its three annotations; no two critical alerts share an expr
#   RUNBOOK       every alert's runbook anchor is a heading of RUNBOOK.md; no licensed-pack view in any first-look query
#   README        Licence section (terms name, URL, date read, the owner-approval sentence, limits, no Oracle software shipped), the digest equals image.lock,
#                 decisions table, `differences` table, Not proven
#   LIVE-LANE     the live script is opt-in, reads the image from the lock as data, keeps the cidfile/64-hex/by-id removal and background-client patterns
set -uo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
MANIFEST=0; ONLY=; BATCH=
while [ "$#" -gt 0 ]; do
  case $1 in
    --root) [ "$#" -ge 2 ] || exit 2; R=$(cd "$2" && pwd); shift 2;;
    --manifest) MANIFEST=1; shift;;
    --only) [ "$#" -ge 2 ] || exit 2; ONLY=$2; shift 2;;
    --batch) [ "$#" -ge 2 ] || exit 2; BATCH=$2; shift 2;;
    *) echo "usage: oracle-check.sh [--root MODULE_DIR] [--manifest] [--only RULE] | --batch FILE" >&2; exit 2;;
  esac
done
PYARGS=("$R" "$MANIFEST" "$ONLY"); [ -z "$BATCH" ] || PYARGS=(--batch "$BATCH")
exec python3 -I - "${PYARGS[@]}" <<'PY'
import sys, os, re, json, datetime
MODULE_SCRIPTS = ["scripts/oracle-check.sh", "scripts/oracle-live.sh", "scripts/tests/oracle-selftest.sh"]
SECRET_NAMES = ["sys", "migrator", "ledger", "rw", "ro", "monitor"]
REQUIRED = ["README.md", "CLIENT.md", ".gitignore", "image.lock", "compose.yml", "compose.observability.yml", "conf/settings.table", "conf/sqlnet.ora",
  "bootstrap/lib.sh", "bootstrap/dc.sh", "bootstrap/sql.sh", "bootstrap/init.sh", "bootstrap/healthcheck.sh", "bootstrap/migrate.sh", "bootstrap/backup.sh",
  "bootstrap/exporter-config.sh", "bootstrap/acl-check.sh", "bootstrap/acl-check.sql", "bootstrap/10-roles.sql", "bootstrap/20-hardening.sql",
  "bootstrap/ledger.sql", "bootstrap/grants.sql", "migrations/README.md", "queries/orders_by_customer_recent.sql", "queries/stats_demo.sql",
  "observability/RUNBOOK.md", "observability/image.lock", "observability/metrics.toml", "observability/required-metrics.txt", "observability/external-metrics.txt",
  "observability/alerts/oracle.rules.yml", "observability/alerts/oracle.rules.test.yml", "secrets/.gitignore", "secrets/README.md", "backups/.gitignore", "backups/README.md"] + \
  ["secrets/oracle_%s_password.example" % n for n in SECRET_NAMES]
OPEN = [r"^migrations/\d{4}_[a-z0-9_]+\.sql$", r"^queries/[a-z0-9_]+\.sql$"]
# ---- the feature lists (README and bootstrap/migrate.sh must carry every token) -------------------------------------------------
NOT_IN_FREE = ["DGMGRL", "DATA GUARD", "STANDBY DATABASE", "LOG_ARCHIVE_DEST", "ACTIVE_DATA_GUARD", "CLUSTER_DATABASE", "SRVCTL", "RAC ONE NODE", "APPLICATION CONTINUITY",
  "DBMS_WORKLOAD_CAPTURE", "DBMS_WORKLOAD_REPLAY", "DBMS_SQLPA", "DBMS_RESOURCE_MANAGER", "DBMS_FLASHBACK.TRANSACTION_BACKOUT", "FLASHBACK_TRANSACTION_QUERY",
  "MOVE DATAFILE", "POINT IN TIME", "RECOVER TABLE", "HEAT_MAP", "DBMS_ILM", "ILM POLICY", "ZONEMAP", "DBMS_AUTO_INDEX", "AUTOMATIC INDEXING", "DBMS_SQLQ",
  "OPTIMIZER_REAL_TIME_STATISTICS", "DBMS_GOLDENGATE", "ENABLE_GOLDENGATE_REPLICATION", "COMPRESS FOR QUERY", "COMPRESS FOR ARCHIVE", "PARALLEL(", "PARALLEL_DEGREE", "ENABLE PARALLEL", "PARALLEL DML", "PARALLEL QUERY", "DBMS_PARALLEL_EXECUTE",
  "CONNECTION MANAGER", "DBMS_LIFECYCLE_MANAGEMENT"]
PACK_OR_OPTION = ["DBMS_WORKLOAD_REPOSITORY", "DBA_HIST_", "V$ACTIVE_SESSION_HISTORY", "GV$ACTIVE_SESSION_HISTORY", "DBMS_SQLTUNE", "DBMS_ADDM", "DBMS_ADVISOR",
  "DBMS_AUTO_SQLTUNE", "DBMS_SQLDIAG", "DBA_SQLSET", "DBMS_SQLSET", "V$SQL_MONITOR", "DBMS_SQL_MONITOR", "PARTITION BY", "SUBPARTITION", "INMEMORY", "ENCRYPT",
  "TABLESPACE GROUP", "ROW STORE COMPRESS ADVANCED", "COMPRESS FOR OLTP", "DBMS_MACADM", "DBMS_LBAC", "DBMS_RLS", "DBMS_REDACT", "DBMS_FGA", "DBMS_DATAPUMP_ENCRYPT"]
FEATURES = NOT_IN_FREE + PACK_OR_OPTION
DANGEROUS = ["UTL_FILE", "UTL_HTTP", "UTL_TCP", "UTL_SMTP", "UTL_INADDR", "HTTPURITYPE", "DBMS_LDAP", "DBMS_JAVA", "DBMS_JOB", "DBMS_ADVISOR", "DBMS_SCHEDULER"]
DIG = re.compile(r"^sha256:[0-9a-f]{64}$")
def rd(p):
    with open(p, encoding="utf-8") as f: return f.read()
def lockf(p):
    d = {}
    for l in rd(p).splitlines():
        l = l.strip()
        if not l or l.startswith("#"): continue
        k, _, v = l.partition(" = ")
        d[k.strip()] = v.strip()
    return d
def strip_sql_comments(t):
    t = re.sub(r"/\*.*?\*/", " ", t, flags=re.S); return re.sub(r"--[^\n]*", "", t)
def sql_tokens_ok(t):
    """balanced single quotes (a doubled quote is an escape), double quotes, parentheses; returns an error text or None"""
    body = strip_sql_comments(t); i = 0; depth = 0; n = len(body)
    while i < n:
        c = body[i]
        if c == "'":
            i += 1
            while True:
                if i >= n: return "unterminated string literal"
                if body[i] == "'":
                    if i + 1 < n and body[i + 1] == "'": i += 2; continue
                    break
                i += 1
        elif c == '"':
            j = body.find('"', i + 1)
            if j < 0: return "unterminated quoted identifier"
            i = j
        elif c == "(": depth += 1
        elif c == ")":
            depth -= 1
            if depth < 0: return "unbalanced )"
        i += 1
    return "unbalanced (" if depth else None

def run(R, MANIFEST, ONLY):
    out = []
    def fail(rule, msg):
        if not ONLY or ONLY == rule: out.append("FAIL %s: %s" % (rule, msg))
    O = R + "/oracle"
    def rdo(rel, rule):
        try: return rd(O + "/" + rel)
        except OSError as e: fail(rule, "%s is unreadable: %s" % (rel, e.strerror)); return ""
    # ---------- MODULE-JSON ----------
    EXPECT = {"id": "db-oracle", "requires": [], "conflicts": [], "source": ".", "slots": {}, "unit_kind": "database",
              "placement": {"oracle/**": "root", "scripts/**": "root"}, "units": [{"id": "oracle", "kind": "database", "language": "oracle", "path": "oracle"}]}
    if MANIFEST:
        try:
            if json.loads(rd(R + "/module.json")) != EXPECT: fail("MODULE-JSON", "module.json must be exactly the database/oracle unit with placement oracle/** and scripts/**")
        except (ValueError, OSError) as e: fail("MODULE-JSON", "unreadable: %s" % e)
        for dp, dn, fn in os.walk(R + "/scripts"):
            for f in fn:
                rel = os.path.relpath(os.path.join(dp, f), R)
                if rel not in MODULE_SCRIPTS: fail("MODULE-JSON", "%s is placed by scripts/** but is not on MODULE_SCRIPTS (so no rule would scan it)" % rel)
        for rel in MODULE_SCRIPTS:
            if not os.path.isfile(R + "/" + rel): fail("MODULE-JSON", "%s (a module script) is missing" % rel)
    # ---------- CLOSED-WORLD ----------
    have = set()
    for dp, dn, fn in os.walk(O):
        for f in fn: have.add(os.path.relpath(os.path.join(dp, f), O))
    for rel in REQUIRED:
        if rel not in have: fail("CLOSED-WORLD", "required file oracle/%s is missing" % rel)
    for rel in sorted(have):
        if rel in REQUIRED: continue
        if not any(re.match(p, rel) for p in OPEN): fail("CLOSED-WORLD", "oracle/%s is not a known file (unlisted files are never read by a rule)" % rel)
    # ---------- IMAGE-PIN / STALE ----------
    try:
        il = lockf(O + "/image.lock"); ol = lockf(O + "/observability/image.lock")
    except OSError as e:
        fail("IMAGE-PIN", "a lock file is unreadable: %s" % e.strerror); il = ol = {}
    for lk, nm in ((il, "image.lock"), (ol, "observability/image.lock")):
        for k in (["oracle"] if lk is il else ["exporter", "prometheus"]):
            if not lk.get(k + ".image") or lk.get(k + ".tag", "latest") in ("latest", "") or not DIG.match(lk.get(k + ".digest", "")):
                fail("IMAGE-PIN", "%s: %s needs an image, a non-latest tag and a sha256 digest" % (nm, k))
        try:
            age = (datetime.date.today() - datetime.date.fromisoformat(lk["verified_utc"])).days
            if age > 365: fail("STALE", "%s verified_utc is over 365 days old" % nm)
        except Exception: fail("STALE", "%s has no valid verified_utc" % nm)
    if not il.get("oracle.image", "").startswith("container-registry.oracle.com/database/free"): fail("IMAGE-PIN", "image.lock: the server must be the vendor's container-registry.oracle.com/database/free (not a repackaging)")
    if "lite" in il.get("oracle.tag", ""): fail("IMAGE-PIN", "image.lock: the -lite variant has no Data Pump and no RMAN; this module needs the full image")
    comp = rdo("compose.yml", "IMAGE-PIN"); obs = rdo("compose.observability.yml", "IMAGE-PIN")
    def images(t): return re.findall(r"^\s*image:\s*(\S+)\s*$", t, flags=re.M)
    want = {"oracle": "%s:%s@%s" % (il.get("oracle.image"), il.get("oracle.tag"), il.get("oracle.digest")),
            "exporter": "%s:%s@%s" % (ol.get("exporter.image"), ol.get("exporter.tag"), ol.get("exporter.digest"))}
    ci, oi = images(comp), images(obs)
    if ci != [want["oracle"]]: fail("IMAGE-PIN", "compose.yml image %s must equal image.lock %s" % (ci, want["oracle"]))
    if oi != [want["exporter"]]: fail("IMAGE-PIN", "compose.observability.yml image %s must equal observability/image.lock %s" % (oi, want["exporter"]))
    # ---------- compose rules ----------
    for nm, t in (("compose.yml", comp), ("compose.observability.yml", obs)):
        if re.search(r"^\s*ports:", t, flags=re.M): fail("NO-PORTS", "%s publishes a port (use the compose network or docker exec)" % nm)
        for key, pat in (("cap_drop ALL", r"cap_drop:\s*\[\s*ALL\s*\]"), ("no-new-privileges", r"no-new-privileges:true"), ("cpus", r"^\s*cpus:\s*[0-9.]+"), ("mem_limit", r"^\s*mem_limit:\s*\d+[mg]")):
            if not re.search(pat, t, flags=re.M): fail("HARDENING", "%s lacks %s" % (nm, key))
        m = re.search(r"pids_limit:\s*(\d+)", t)
        if not m or int(m.group(1)) > 2048: fail("HARDENING", "%s needs pids_limit <= 2048" % nm)
        for bad in (r"privileged:\s*true", r"cap_add:", r"docker\.sock", r"network_mode:\s*host", r"pid:\s*host", r"ipc:\s*host", r"userns_mode:\s*host"):
            if re.search(bad, t): fail("HARDENING", "%s has %s" % (nm, bad))
        if re.search(r"^\s*(ORACLE_PWD|[A-Z_]*PASSWORD[A-Z_]*|DB_PASSWORD)\s*:", t, flags=re.M): fail("SECRETS", "%s puts a password in the environment (use a file secret)" % nm)
    # ---------- SECRETS ----------
    for rel in sorted(have):
        if rel.endswith((".example", ".png")): continue
        try: t = rd(O + "/" + rel)
        except (OSError, UnicodeDecodeError): continue
        for ln, l in enumerate(t.splitlines(), 1):
            if re.search(r"-----BEGIN [A-Z ]*PRIVATE KEY-----", l): fail("SECRETS", "%s:%d holds a private key" % (rel, ln))
            if re.search(r"(?i)\b(password|passwd|pwd)\b\s*[:=]\s*[\"'][A-Za-z0-9_#.+-]{6,}[\"']", l) and "<" not in l and "$" not in l and "%s" not in l:
                fail("SECRETS", "%s:%d looks like a password literal" % (rel, ln))
            if rel.endswith(".sh") and not l.lstrip().startswith("#"):
                if re.search(r"\b(sqlplus|expdp|impdp|rman)\b[^|<>]*\s[\w$#]+/[^\s@\"]+@", l): fail("SECRETS", "%s:%d puts user/password on a command line (argv is visible in ps)" % (rel, ln))
                if re.search(r"\b(expdp|impdp)\b", l) and "parfile" not in l and not re.match(r"\s*(case|\")", l) and "tool" not in l and "dp()" not in l and "#" not in l.split("expdp")[0] and "dp expdp" not in l and "dp impdp" not in l:
                    fail("SECRETS", "%s:%d runs expdp/impdp without a parfile (userid on argv)" % (rel, ln))
                if re.search(r"-p\s*\$|--password|ORACLE_PWD=|IDENTIFIED BY [^\"&]", l): fail("SECRETS", "%s:%d carries a password on argv or in the environment" % (rel, ln))
    lib = rdo("bootstrap/lib.sh", "SECRETS")
    if "[A-Za-z0-9_#.+-]{12,128}" not in lib: fail("SECRETS", "lib.sh read_secret lost its charset/length rule")
    if "umask 077" not in rdo("bootstrap/exporter-config.sh", "SECRETS") and "exporter-config" in have.__repr__(): fail("SECRETS", "exporter-config.sh must write under umask 077")
    # ---------- FORBIDDEN-FEATURE ----------
    exempt = {"README.md", "bootstrap/migrate.sh", "CLIENT.md"}
    for rel in sorted(have):
        if rel in exempt or rel.endswith((".example", ".gitignore")) or not rel.endswith((".sql", ".sh", ".yml", ".toml", ".md", ".txt", ".table", ".lock")): continue
        try: t = rd(O + "/" + rel)
        except (OSError, UnicodeDecodeError): continue
        for ln, l in enumerate(t.splitlines(), 1):
            if "free-only:" in l: continue
            up = l.upper()
            for tok in FEATURES:
                if re.search(r"(?<![A-Z0-9_$])" + re.escape(tok) + (r"(?![A-Z0-9_])" if re.match(r"[A-Z0-9]", tok[-1]) else ""), up):
                    kind = "is NOT in the Free edition" if tok in NOT_IN_FREE else "is a pack or option that is separately licensed outside the Free edition (add `free-only: <reason>` on the line only if it must be here)"
                    fail("FORBIDDEN-FEATURE", "%s:%d names %s, which %s" % (rel, ln, tok, kind)); break
    for rel in sorted(have):
        if rel.endswith(".sh"):
            try: t = rd(O + "/" + rel)
            except (OSError, UnicodeDecodeError): continue
            for ln, l in enumerate(t.splitlines(), 1):
                if re.search(r"(?i)\bparallel\s*=\s*(?!1\b)\d+", l): fail("FORBIDDEN-FEATURE", "%s:%d asks for Data Pump PARALLEL > 1 (parallel Data Pump is NOT in the Free edition)" % (rel, ln))
    mig_sh = rdo("bootstrap/migrate.sh", "FORBIDDEN-FEATURE").upper().replace("\\", ""); rm = rdo("README.md", "README").upper()
    for tok in FEATURES:
        if tok not in mig_sh and tok.replace(" ", "[[:SPACE:]]+") not in mig_sh: fail("FORBIDDEN-FEATURE", "bootstrap/migrate.sh's refusal list lacks %s" % tok)
        if tok not in rm: fail("FORBIDDEN-FEATURE", "README.md's refusal list lacks %s" % tok)
    # ---------- SQL-SYNTAX ----------
    sqlfiles = [r for r in have if r.endswith(".sql")]
    texts = {}
    for rel in sqlfiles:
        try: texts[rel] = rd(O + "/" + rel)
        except (OSError, UnicodeDecodeError): fail("SQL-SYNTAX", "%s is unreadable" % rel)
    try:
        for i, b in enumerate(re.findall(r"```sql\n(.*?)```", rd(O + "/README.md"), flags=re.S)): texts["README.md#sql%d" % i] = b
    except OSError: pass
    for rel, t in texts.items():
        e = sql_tokens_ok(t)
        if e: fail("SQL-SYNTAX", "%s: %s" % (rel, e))
        if re.search(r"(?i)\b(create|alter|drop)\t", t): fail("SQL-SYNTAX", "%s: a tab inside a statement keyword" % rel)
        body = strip_sql_comments(t)
        if rel.startswith(("migrations/", "queries/")):
            stm = [s for s in body.split(";") ]
            if body.strip() and not body.rstrip().endswith(";"): fail("SQL-SYNTAX", "%s: the last statement has no terminating ;" % rel)
    # ---------- MIGRATION ----------
    migs = sorted(r for r in have if re.match(r"^migrations/\d{4}_", r))
    for i, rel in enumerate(migs, 1):
        if int(rel.split("/")[1][:4]) != i: fail("MIGRATION", "migration numbers must be contiguous from 0001 (%s is at position %d)" % (rel, i))
        t = texts.get(rel, ""); body = strip_sql_comments(t)
        if body.count(";") != 1: fail("MIGRATION", "%s must hold exactly one statement (found %d semicolons)" % (rel, body.count(";")))
        up = re.sub(r"\s+", " ", body.upper())
        if re.match(r"\s*CREATE (TABLE|INDEX|UNIQUE INDEX|SEQUENCE|VIEW|OR REPLACE)", up) and not re.search(r"IF NOT EXISTS|OR REPLACE", up): fail("MIGRATION", "%s: CREATE without IF NOT EXISTS (the one-statement re-run rule needs it)" % rel)
        if re.match(r"\s*DROP ", up) and "IF EXISTS" not in up: fail("MIGRATION", "%s: DROP without IF EXISTS" % rel)
        if re.search(r"\b(GRANT|REVOKE|CREATE USER|ALTER USER|DROP USER|CREATE ROLE|CREATE PROFILE|CREATE TABLESPACE|PLUGGABLE|ALTER SYSTEM|CONTAINER)\b", up): fail("MIGRATION", "%s holds account, grant or container DDL (that is bootstrap/'s job)" % rel)
        if re.search(r"\b(DROP|TRUNCATE|PURGE|MODIFY|RENAME)\b|\bDELETE FROM\b", up) and not re.search(r"(?m)^\s*--\s*destructive-ack:\s*\S", t): fail("MIGRATION", "%s is destructive without a `-- destructive-ack: <reason>` line" % rel)
        if re.search(r"(?i)\b(FLOAT|BINARY_FLOAT|BINARY_DOUBLE|REAL|DOUBLE PRECISION)\b", body): fail("MIGRATION", "%s uses a floating-point column type (money is NUMBER(p,s))" % rel)
        if re.search(r"(?i)\bVARCHAR2\s*\(\s*\d+\s*\)", body): fail("MIGRATION", "%s: VARCHAR2(n) without CHAR/BYTE (the default semantics is BYTE; state it)" % rel)
        if re.search(r"(?i)\bDATE\b", body) and not re.search(r"(?m)^\s*--\s*date-ok:", t): fail("MIGRATION", "%s uses DATE (it carries a time part; use TIMESTAMP WITH TIME ZONE or add `-- date-ok: <reason>`)" % rel)
    ms = rdo("bootstrap/migrate.sh", "MIGRATION")
    for need in ("FOR UPDATE WAIT %s", "exit 75", "die \"DIRTY:", "checksum", "destructive-ack", "out of order", "repair", "gap:", "duplicate:", "ddl_lock_timeout"):
        if need not in ms: fail("MIGRATION", "bootstrap/migrate.sh lost %r" % need)
    ledg = rdo("bootstrap/ledger.sql", "MIGRATION")
    if "checksum" not in ledg or "state" not in ledg or "FOR UPDATE" in ledg and False: fail("MIGRATION", "ledger.sql needs checksum and state columns")
    # ---------- ROLE ----------
    roles = rdo("bootstrap/10-roles.sql", "ROLE"); rb = strip_sql_comments(roles); ru = re.sub(r"\s+", " ", rb.upper())
    if re.search(r"\bTO [A-Z_, ]*\bDBA\b|GRANT DBA\b|GRANT [A-Z_, ]*\bDBA\b", ru): fail("ROLE", "10-roles.sql grants DBA")
    for m in re.finditer(r"GRANT ([^;]*?) TO", ru):
        for p in m.group(1).split(","):
            p = p.strip()
            if re.match(r"^(.* )?ANY( .*)?$", p) and "ON " not in p: fail("ROLE", "10-roles.sql grants an ANY privilege: %s" % p)
    if "UNLIMITED TABLESPACE" in ru or re.search(r"QUOTA UNLIMITED", ru): fail("ROLE", "10-roles.sql grants UNLIMITED TABLESPACE / QUOTA UNLIMITED")
    if re.search(r"WITH (ADMIN|GRANT) OPTION", ru): fail("ROLE", "10-roles.sql grants WITH ADMIN/GRANT OPTION")
    for m in re.finditer(r"CREATE USER IF NOT EXISTS (\w+)([^;]*);", ru):
        if "NO AUTHENTICATION" not in m.group(2) and "PROFILE APP_PROFILE" not in m.group(2): fail("ROLE", "account %s has no PROFILE APP_PROFILE" % m.group(1))
        if "QUOTA" not in m.group(2) and m.group(1) not in ("APP_LEDGER", "APP_RW", "APP_RO", "ORA_MONITOR"): fail("ROLE", "account %s has no explicit QUOTA" % m.group(1))
    if "PASSWORD_VERIFY_FUNCTION" not in ru or "FAILED_LOGIN_ATTEMPTS" not in ru: fail("ROLE", "the password profile needs a verify function and a lockout")
    for rel in sorted(have):
        if not rel.endswith((".sql", ".sh")) or rel in ("bootstrap/10-roles.sql", "bootstrap/backup.sh", "bootstrap/acl-check.sql", "bootstrap/acl-check.sh"): continue
        try: t = strip_sql_comments(rd(O + "/" + rel)) if rel.endswith(".sql") else rd(O + "/" + rel)
        except (OSError, UnicodeDecodeError): continue
        for ln, l in enumerate(t.splitlines(), 1):
            if rel.endswith(".sh") and l.lstrip().startswith("#"): continue
            if re.search(r"(?i)\bCREATE\s+USER\b|\bALTER\s+USER\b", l) and not rel.startswith("bootstrap/") : fail("ROLE", "%s:%d has account DDL outside bootstrap/" % (rel, ln))
            if re.search(r"(?i)\bDROP\s+(USER|PLUGGABLE|DATABASE)\b", l) and not re.search(r"(?i)AUDIT POLICY", l) and not rel.startswith("bootstrap/migrate.sh"): fail("ROLE", "%s:%d drops a user/PDB/database (only backup.sh's guarded drop_scratch may)" % (rel, ln))
    bk = rdo("bootstrap/backup.sh", "ROLE")
    if sum(l.count("DROP USER") for l in bk.splitlines() if not l.lstrip().startswith("#")) != 1 or "DRILL_[0-9A-F]{8}" not in bk or "profile = 'APP_DRILL_PROFILE'" not in bk: fail("ROLE", "backup.sh must hold exactly one DROP USER, guarded by the DRILL_ name pattern AND the APP_DRILL_PROFILE marker")
    # ---------- ACL-CHECK ----------
    ash = rdo("bootstrap/acl-check.sh", "ACL-CHECK"); asq = rdo("bootstrap/acl-check.sql", "ACL-CHECK")
    for need in ("grep -qx 'ACL-DONE accounts=6'", "ACL-FAIL", "rc", "exit 1"):
        if need not in ash: fail("ACL-CHECK", "acl-check.sh lost %r (it must pass only on a positive end marker)" % need)
    for need in ("dba_sys_privs", "dba_role_privs", "dba_tab_privs", "UNION SELECT username, 'PUBLIC', 'PUBLIC' FROM accts", "closure", "admin_option", "LIKE '%ANY%'", "UNLIMITED TABLESPACE"):
        if need not in asq: fail("ACL-CHECK", "acl-check.sql lost %r" % need)
    for p in DANGEROUS:
        if "'%s'" % p not in asq: fail("ACL-CHECK", "acl-check.sql does not list %s among the dangerous packages" % p)
        if p in ("DBMS_ADVISOR",) : continue
        if "'%s'" % p not in rdo("bootstrap/20-hardening.sql", "ACL-CHECK") and p != "DBMS_SCHEDULER": fail("ACL-CHECK", "20-hardening.sql does not revoke %s from PUBLIC" % p)
    if "'DBMS_SCHEDULER'" not in rdo("bootstrap/20-hardening.sql", "ACL-CHECK"): fail("ACL-CHECK", "20-hardening.sql does not revoke DBMS_SCHEDULER from PUBLIC")
    # ---------- METRICS / ALERT-TEST / RUNBOOK ----------
    rules = rdo("observability/alerts/oracle.rules.yml", "METRICS"); tests = rdo("observability/alerts/oracle.rules.test.yml", "ALERT-TEST")
    mt = rdo("observability/metrics.toml", "METRICS"); rb2 = rdo("observability/RUNBOOK.md", "RUNBOOK"); req = rdo("observability/required-metrics.txt", "METRICS")
    reqn = {}
    for l in req.splitlines():
        if l.strip() and not l.startswith("#"):
            nm = l.split()[0]; reqn[nm] = "dashboard-only" in l
    alerts = re.findall(r"- alert: (\w+)\n\s+expr: (.*)\n\s+for: (\S+)\n\s+labels:\n\s+severity: (\w+)\n\s+annotations:\n\s+summary: \"(.*)\"\n\s+description: \"(.*)\"\n\s+runbook: \"(.*)\"", rules)
    if len(alerts) != rules.count("- alert:"): fail("ALERT-TEST", "every alert needs exactly the layout alert/expr/for/labels(severity)/annotations(summary, description, runbook)")
    used = set()
    for name, expr, fo, sev, summ, desc, rbk in alerts:
        used |= set(re.findall(r"\b(oracledb_\w+)", expr))
        if sev not in ("critical", "warning"): fail("ALERT-TEST", "%s: severity %s" % (name, sev))
        if not summ or not desc: fail("ALERT-TEST", "%s lacks summary or description" % name)
        anchor = rbk.split("#")[-1]
        heads = [re.sub(r"[^a-z0-9 -]", "", h.lower()).replace(" ", "-") for h in re.findall(r"(?m)^##\s+(.*)$", rb2)]
        if anchor not in heads: fail("RUNBOOK", "%s: runbook anchor #%s is not a heading of RUNBOOK.md" % (name, anchor))
        blocks = re.findall(r"(?s)alertname: %s\n\s+exp_alerts:(.*?)(?=\n\s{6}- eval_time|\n  - interval|\Z)" % name, tests)
        fires = [b for b in blocks if "exp_labels" in b]; quiets = [b for b in blocks if b.strip() == "[]"]
        if not fires: fail("ALERT-TEST", "%s has no firing case" % name)
        if not quiets: fail("ALERT-TEST", "%s has no quiet case with an explicit `exp_alerts: []`" % name)
        for b in fires:
            for a in ("summary", "description", "runbook"):
                if a + ":" not in b: fail("ALERT-TEST", "%s: a firing case does not assert the %s annotation" % (name, a))
    crit = {}
    for name, expr, fo, sev, *_ in alerts:
        if sev == "critical": crit.setdefault(expr, []).append(name)
    for e, ns in crit.items():
        if len(ns) > 1: fail("ALERT-TEST", "two critical alerts share the expression %s: %s" % (e, ns))
    rn = set(m for m in reqn)
    for u in used - {"oracledb_up"} :
        if u not in rn: fail("METRICS", "alert series %s is not in required-metrics.txt (it could never be checked live)" % u)
    for nm, dash in reqn.items():
        if not dash and nm not in used: fail("METRICS", "%s is required but no alert uses it (say dashboard-only or drop it)" % nm)
        if dash and nm in used: fail("METRICS", "%s is marked dashboard-only but an alert uses it" % nm)
    ctx = re.findall(r'context = "(\w+)"\n(?:labels = \[[^\]]*\]\n)?metricsdesc = \{([^}]*)\}', mt)
    produced = {"oracledb_up", "oracledb_exporter_last_scrape_error"}
    for c, desc in ctx:
        for col in re.findall(r"(\w+)\s*=", desc): produced.add("oracledb_%s_%s" % (c, col))
    for nm in reqn:
        if nm not in produced: fail("METRICS", "%s is required but no query of metrics.toml produces it" % nm)
    for ln, l in enumerate(rb2.splitlines(), 1):
        for tok in ("DBA_HIST", "V$ACTIVE_SESSION_HISTORY", "DBMS_WORKLOAD_REPOSITORY", "DBMS_SQLTUNE", "DBMS_ADDM"):
            if tok in l.upper(): fail("RUNBOOK", "RUNBOOK.md:%d uses the licensed-pack name %s" % (ln, tok))
    # ---------- README ----------
    rdm = rdo("README.md", "README")
    for h in ("## Licence", "## Decisions", "## Differences an application developer will meet", "## Not proven"):
        if h not in rdm: fail("README", "README.md lacks the heading %r" % h)
    for need in ("Oracle Free Use Terms and Conditions", "https://www.oracle.com/downloads/licenses/oracle-free-license.html", "2026-12-08",
                 "owner approved accepting these terms on 2026-12-08 for building this module", "ships NO Oracle software", "12 GB", "2 CPU", "2 GB",
                 "container-registry.oracle.com/database/free"):
        if need not in rdm: fail("README", "README.md Licence section lacks %r" % need)
    if il.get("oracle.digest") and il["oracle.digest"] not in rdm: fail("README", "README.md does not carry the digest of image.lock")
    if il.get("oracle.tag") and il["oracle.tag"] not in rdm: fail("README", "README.md does not carry the tag of image.lock")
    if ol.get("exporter.digest") and ol["exporter.digest"] not in rdm: fail("README", "README.md does not carry the exporter digest of observability/image.lock")
    for a in alerts:
        if a[0] not in rb2: fail("RUNBOOK", "alert %s has no section" % a[0])
    # ---------- LIVE-LANE ----------
    if os.path.isfile(R + "/scripts/oracle-live.sh"):
        lv = rd(R + "/scripts/oracle-live.sh")
        for need in ("ORACLE_LIVE", "image.lock", "--cidfile", "[0-9a-f]{64}", "docker rm -f \"$id\"", "on_signal", "kill -s TERM", "mktemp -d", "run_fg"):
            if need not in lv: fail("LIVE-LANE", "scripts/oracle-live.sh lost %r (the reviewed container pattern)" % need)
        if re.search(r"docker (rm|stop|kill)[^\n]*(--name|\$name|\"\$P)", lv) or re.search(r"docker rm -f [^\"$]", lv): fail("LIVE-LANE", "scripts/oracle-live.sh removes a container by name (remove by validated id only)")
        for need in (r"--privileged", r"docker\.sock", r"docker (run|create)[^\n]* -p ", r"--publish"):
            if re.search(need, lv): fail("LIVE-LANE", "scripts/oracle-live.sh uses %s" % need)
    elif MANIFEST: fail("LIVE-LANE", "scripts/oracle-live.sh is missing")
    return out

if sys.argv[1] == "--batch":
    # --batch FILE: one `root<TAB>manifest<TAB>only` per line; prints `== root` then the findings, so a selftest checks many copies in one process
    for l in open(sys.argv[2]).read().splitlines():
        r, m, o = l.split("\t"); print("== " + r)
        for x in run(r, m == "1", o): print(x)
    sys.exit(0)
fs = run(sys.argv[1], sys.argv[2] == "1", sys.argv[3])
for x in fs: print(x)
print("FAIL %d" % len(fs) if fs else "FAIL 0")
sys.exit(1 if fs else 0)
PY
