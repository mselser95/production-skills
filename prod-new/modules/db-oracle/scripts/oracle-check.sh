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
#   MIGRATION     NNNN_snake.sql contiguous from 0001, ONE statement per file, IF [NOT] EXISTS, no GRANT/account DDL, destructive needs an ack, runner keeps its refusals + lock, and executes through bootstrap/Exec.java (JDBC), never SQL*Plus
#   ROLE          10-roles.sql: no DBA, no ANY privilege, no UNLIMITED TABLESPACE, no ADMIN/GRANT OPTION, explicit quotas, a password profile with a verify function;
#                 account DDL only in bootstrap/; the only DROP USER is backup.sh's guarded drop_scratch
#   ACL-CHECK     acl-check.sh/.sql keep their fail-closed shape (positive end marker, fail count, exit code) and read direct, role and PUBLIC paths
#   METRICS       required-metrics.txt vs alerts vs metrics.toml: no unknown name, no orphan, every alert series is produced by a metric query
#   ALERT-TEST    every alert has a firing case and a quiet case with `exp_alerts: []` explicit, and its three annotations; no two critical alerts share an expr
#   RUNBOOK       every alert's runbook anchor is a heading of RUNBOOK.md; no licensed-pack view in any first-look query
#   README        Licence section (terms name, URL, date read, the owner-approval sentence, limits, no Oracle software shipped), the digest equals image.lock,
#                 decisions table, `differences` table, Not proven
#   MAKEFILE      the unit Makefile ships check-fast (runs this check), verify (check-fast + rules-test + the selftest) and test (the live lane, opt-in); `test` is never a prerequisite of check-fast or verify
#   REPO-YAML     (only where a repo.yaml exists: an assembled repository) it lists the unit database/oracle at path oracle, language oracle
#   LIVE-GATE     the live script's ORACLE_LIVE=1 opt-in is the single statement directly after `set -uo pipefail`, on one line at column 0, ending in `exit 3; }`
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
exec python3 -I -B - ${PYARGS[@]+"${PYARGS[@]}"} <<'PY'
import sys, os, re, json, datetime
MODULE_SCRIPTS = ["scripts/oracle-check.sh", "scripts/oracle-live.sh", "scripts/tests/oracle-selftest.sh"]
SECRET_NAMES = ["sys", "migrator", "ledger", "rw", "ro", "monitor"]
REQUIRED = ["README.md", "CLIENT.md", ".gitignore", "Makefile", "image.lock", "compose.yml", "compose.observability.yml", "conf/settings.table", "conf/sqlnet.ora",
  "bootstrap/lib.sh", "bootstrap/oracle_sql.py", "bootstrap/dc.sh", "bootstrap/sql.sh", "bootstrap/init.sh", "bootstrap/healthcheck.sh", "bootstrap/migrate.sh", "bootstrap/Exec.java", "bootstrap/backup.sh",
  "bootstrap/exporter-config.sh", "bootstrap/acl-check.sh", "bootstrap/acl-check.sql", "bootstrap/10-roles.sql", "bootstrap/20-hardening.sql",
  "bootstrap/ledger.sql", "bootstrap/grants.sql", "migrations/README.md", "queries/orders_by_customer_recent.sql", "queries/stats_demo.sql",
  "observability/RUNBOOK.md", "observability/image.lock", "observability/metrics.toml", "observability/required-metrics.txt", "observability/external-metrics.txt",
  "observability/alerts/oracle.rules.yml", "observability/alerts/oracle.rules.test.yml", "secrets/.gitignore", "secrets/README.md", "backups/.gitignore", "backups/README.md"] + \
  ["secrets/oracle_%s_password.example" % n for n in SECRET_NAMES]
OPEN = [r"^migrations/\d{4}_[a-z0-9_]+\.sql$", r"^queries/[a-z0-9_]+\.sql$"]
# the feature lists and the SQL reader live in oracle/bootstrap/oracle_sql.py (ONE copy: the runner executes the same file)
def load_sql(root):
    import importlib.util
    p = root + "/oracle/bootstrap/oracle_sql.py"
    if not os.path.isfile(p): return None
    sp = importlib.util.spec_from_file_location("oracle_sql", p); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m); return m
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
class _FeatureRE(dict):
    def __missing__(self, tok):
        r = self[tok] = re.compile(r"(?<![A-Z0-9_$.])" + re.escape(tok) + (r"(?![A-Z0-9_])" if re.match(r"[A-Z0-9]", tok[-1]) else ""))
        return r
FEATURE_RE = _FeatureRE()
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
    OSQL = None
    try: OSQL = load_sql(R)
    except Exception as e: fail("CLOSED-WORLD", "bootstrap/oracle_sql.py does not load: %s" % e)
    if OSQL is None:
        fail("CLOSED-WORLD", "bootstrap/oracle_sql.py (the shared SQL reader) is missing"); return out
    NOT_IN_FREE, PACK_OR_OPTION, FEATURES, DANGEROUS = OSQL.NOT_IN_FREE, OSQL.PACK_OR_OPTION, OSQL.FEATURES, OSQL.PUBLIC_REVOKED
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
    if ci != [want["oracle"]] * 2: fail("IMAGE-PIN", "compose.yml has the services oracle and migrate, both on the image of image.lock: %s must equal 2 x %s" % (ci, want["oracle"]))
    if oi != [want["exporter"]]: fail("IMAGE-PIN", "compose.observability.yml image %s must equal observability/image.lock %s" % (oi, want["exporter"]))
    # ---------- compose rules ----------
    for nm, t in (("compose.yml", comp), ("compose.observability.yml", obs)):
        if re.search(r"^\s*ports:", t, flags=re.M): fail("NO-PORTS", "%s publishes a port (use the compose network or docker exec)" % nm)
        for key, pat in (("cap_drop ALL", r"cap_drop:\s*\[\s*ALL\s*\]"), ("no-new-privileges", r"no-new-privileges:true"), ("cpus", r"^\s*cpus:\s*[0-9.]+"), ("mem_limit", r"^\s*mem_limit:\s*\d+[mg]")):
            need_n = 2 if nm == "compose.yml" else 1          # the server AND the migrate client are both hardened
            if len(re.findall(pat, t, flags=re.M)) < need_n: fail("HARDENING", "%s lacks %s (every service needs it)" % (nm, key))
        pl = [int(x) for x in re.findall(r"pids_limit:\s*(\d+)", t)]
        if len(pl) < (2 if nm == "compose.yml" else 1) or any(x > 2048 for x in pl): fail("HARDENING", "%s needs pids_limit <= 2048 on every service" % nm)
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
    exempt = {"README.md", "CLIENT.md", "bootstrap/oracle_sql.py"}
    def free_only_lines(comments):
        return {ln for c, ln in comments if "free-only:" in c} | {ln + 1 for c, ln in comments if "free-only:" in c}
    for rel in sorted(have):
        if rel in exempt or rel.endswith((".example", ".gitignore")) or not rel.endswith((".sql", ".sh", ".yml", ".toml", ".md", ".txt", ".table", ".lock", ".py", ".ora")): continue
        try: t = rd(O + "/" + rel)
        except (OSError, UnicodeDecodeError): continue
        if rel.endswith(".sql"):
            # SQL is TOKENISED first (literals, quoted identifiers and comments are masked), so a name in a string is not code and a `--` in a string hides nothing
            try: toks, comments = OSQL.tokenize(t)
            except OSQL.SQLError as e: fail("SQL-SYNTAX", "%s: %s" % (rel, e)); continue
            ct, first = OSQL.code_text(toks); fo = free_only_lines(comments)
            # the code, and ALSO the comments (a name in a comment is documentation, but a comment must not smuggle a name past the rule: names in STRING literals are the only masked ones)
            seen = [(name, first + ct.count("\n", 0, off)) for name, off in OSQL.feature_hits(ct)]
            for c, cl in comments:
                seen += [(name, cl + c[:off].count("\n")) for name, off in OSQL.feature_hits(re.sub(r"\s+", " ", c.upper()))]
            for name, ln in seen:
                if name in PACK_OR_OPTION and ln in fo: continue          # the escape is PER NAME and only for the included-but-paid set
                kind = "is NOT in the Free edition (no escape)" if name in NOT_IN_FREE else "is a pack or option that is separately licensed outside the Free edition (add `free-only: <reason>` on the line or the line above only if it must be here)"
                fail("FORBIDDEN-FEATURE", "%s:%d names %s, which %s" % (rel, ln, name, kind))
            continue
        for ln, l in enumerate(t.splitlines(), 1):
            up = l.upper()
            for tok in FEATURES:
                if tok in up and FEATURE_RE[tok].search(up):    # the substring test is a pure prefilter: the pattern needs the literal token
                    if tok in PACK_OR_OPTION and "free-only:" in l: continue          # per name: never for a name that is not in Free
                    kind = "is NOT in the Free edition (no escape)" if tok in NOT_IN_FREE else "is a pack or option that is separately licensed outside the Free edition (add `free-only: <reason>` on the line only if it must be here)"
                    fail("FORBIDDEN-FEATURE", "%s:%d names %s, which %s" % (rel, ln, tok, kind))
    for rel in sorted(have):
        if rel.endswith(".sh"):
            try: t = rd(O + "/" + rel)
            except (OSError, UnicodeDecodeError): continue
            for ln, l in enumerate(t.splitlines(), 1):
                if re.search(r"(?i)\bparallel\s*=\s*(?!1\b)\d+", l): fail("FORBIDDEN-FEATURE", "%s:%d asks for Data Pump PARALLEL > 1 (parallel Data Pump is NOT in the Free edition)" % (rel, ln))
    rm = rdo("README.md", "README").upper()
    for tok in FEATURES:
        if tok not in rm: fail("FORBIDDEN-FEATURE", "README.md's refusal list lacks %s" % tok)
    ms0 = rdo("bootstrap/migrate.sh", "FORBIDDEN-FEATURE")
    if "oracle_sql.py statements" not in ms0: fail("FORBIDDEN-FEATURE", "bootstrap/migrate.sh does not run the shared reader (oracle_sql.py statements): the runner and the check would drift")
    # ---------- SQL-SYNTAX ----------
    texts = {}
    for rel in [r for r in have if r.endswith(".sql")]:
        try: texts[rel] = rd(O + "/" + rel)
        except (OSError, UnicodeDecodeError): fail("SQL-SYNTAX", "%s is unreadable" % rel)
    try:
        for i, b in enumerate(re.findall(r"```sql\n(.*?)```", rd(O + "/README.md"), flags=re.S)): texts["README.md#sql%d" % i] = b
    except OSError: pass
    for rel, t in texts.items():
        try: toks, comments = OSQL.tokenize(t)
        except OSQL.SQLError as e: fail("SQL-SYNTAX", "%s: %s" % (rel, e)); continue
        depth = 0
        for k, v, ln in toks:
            if k == "punct" and v == "(": depth += 1
            elif k == "punct" and v == ")":
                depth -= 1
                if depth < 0: fail("SQL-SYNTAX", "%s:%d: unbalanced )" % (rel, ln)); depth = 0
            elif k == "punct" and v == ";" and depth > 0 and rel.startswith(("migrations/", "queries/")): fail("SQL-SYNTAX", "%s:%d: `;` inside parentheses" % (rel, ln))
        if depth: fail("SQL-SYNTAX", "%s: unbalanced (" % rel)
        if re.search(r"(?i)\b(create|alter|drop)\t", t): fail("SQL-SYNTAX", "%s: a tab inside a statement keyword" % rel)
        if rel.startswith(("migrations/", "queries/")) and toks and not (toks[-1][0] == "punct" and toks[-1][1] == ";"): fail("SQL-SYNTAX", "%s: the last statement has no terminating ;" % rel)
    # ---------- MIGRATION ----------
    migs = sorted(r for r in have if re.match(r"^migrations/\d{4}_", r))
    for i, rel in enumerate(migs, 1):
        if int(rel.split("/")[1][:4]) != i: fail("MIGRATION", "migration numbers must be contiguous from 0001 (%s is at position %d)" % (rel, i))
        t = texts.get(rel, "")
        for msg in OSQL.check_migration(t): fail("MIGRATION", "%s: %s" % (rel, msg))
        try: toks, comments = OSQL.tokenize(t)
        except OSQL.SQLError: continue
        ct, _ = OSQL.code_text(toks); up = re.sub(r"\s+", " ", ct)
        if re.match(r"\s*CREATE (TABLE|INDEX|UNIQUE INDEX|SEQUENCE|VIEW)", up) and not re.search(r"IF NOT EXISTS|OR REPLACE", up): fail("MIGRATION", "%s: CREATE without IF NOT EXISTS (the one-statement re-run rule needs it)" % rel)
        if re.match(r"\s*DROP ", up) and "IF EXISTS" not in up: fail("MIGRATION", "%s: DROP without IF EXISTS" % rel)
        if re.search(r"\b(FLOAT|BINARY_FLOAT|BINARY_DOUBLE|REAL|DOUBLE PRECISION)\b", up): fail("MIGRATION", "%s uses a floating-point column type (money is NUMBER(p,s))" % rel)
        if re.search(r"\bVARCHAR2 \( \d+ \)", up) or re.search(r"\bVARCHAR2\(\d+\)", up): fail("MIGRATION", "%s: VARCHAR2(n) without CHAR/BYTE (the default semantics is BYTE; state it)" % rel)
        if re.search(r"\bDATE\b", up) and not any(c[0].strip().startswith("date-ok:") for c in comments): fail("MIGRATION", "%s uses DATE (it carries a time part; use TIMESTAMP WITH TIME ZONE or add `-- date-ok: <reason>`)" % rel)
    # the reader's LINT (not the security argument: migrations run through the JDBC executor): ordinary SQL line starts are kept, a `;` ending a line inside a comment/literal is refused
    KEEP = ["UPDATE customers\n SET name = 'x'\n WHERE id = 1;\n", "ALTER TABLE orders ADD CONSTRAINT c CHECK (status\n IN ('a', 'b'));\n", "CREATE INDEX IF NOT EXISTS i ON customers (name\nDESC);\n",
            "CREATE VIEW IF NOT EXISTS v AS SELECT 1 FROM dual\nSTART WITH 1 = 1\nCONNECT BY LEVEL < 3;\n", "INSERT INTO customers (email, name)\nSELECT email, name FROM customers WHERE 1 = 0;\n",
            "CREATE TABLE IF NOT EXISTS t (\n id NUMBER(1) DEFAULT 1,\n status VARCHAR2(5 CHAR));\n", "/*+ APPEND */ INSERT INTO customers (email, name) VALUES ('h@x.test', 'H');\n"]
    for k in KEEP:
        bad = [m for m in OSQL.check_migration(k) if "client command" in m or "starts with" in m or "ends with `;`" in m or "blank" in m]
        if bad: fail("MIGRATION", "the reader refuses ordinary SQL (%s): %s" % (k.splitlines()[0][:40], bad[0][:80]))
    for k, why in (("CREATE TABLE IF NOT EXISTS t (n NUMBER(1)) -- x;\nCREATE TABLE IF NOT EXISTS t2 (n NUMBER(1));\n", "a line comment"), ("CREATE TABLE IF NOT EXISTS t (n NUMBER(1)) /* x;\n*/;\n", "a block comment"), ("INSERT INTO customers (email, name) VALUES ('a;\nb', 'c');\n", "a string literal")):
        if not any("ends with `;` inside" in m for m in OSQL.check_migration(k)): fail("MIGRATION", "the reader does not refuse a line that ends with `;` inside %s (SQL*Plus ends the statement there)" % why)
    ms = rdo("bootstrap/migrate.sh", "MIGRATION"); lb = rdo("bootstrap/lib.sh", "MIGRATION")
    for need in ("FOR UPDATE WAIT %s", "exit 75", "die \"DIRTY:", "checksum", "out of order", "repair", "gap:", "duplicate:", "DDLWAIT", "execute()", "Exec.java", "\"$f\" --no-lint", "\"${frames[$v]}\" | execute 2>&1", "grantcall", "v\\$session WHERE username = 'APP_MIGRATOR'"):
        if need not in ms: fail("MIGRATION", "bootstrap/migrate.sh lost %r" % need)
    # THE EXECUTOR: migrations go to the server through the JDBC driver, never through SQL*Plus. One Statement.execute per statement the reader produced, escape processing off.
    ex = rdo("bootstrap/Exec.java", "MIGRATION"); exn = re.sub(r"(?m)//.*$", "", ex)
    for need in ("setEscapeProcessing(false)", "s.execute(sql)", "COUNT [0-9]", "more input than COUNT", "input ended after", "Files.readAllBytes", "setAutoCommit(true)", "setQueryTimeout", "ddl_lock_timeout"):
        if need not in ex: fail("MIGRATION", "bootstrap/Exec.java lost %r (the executor's contract: framing verified first, one execute per statement, no client-side rewriting, a statement timeout)" % need)
    for need in ('"oracle.net.encryption_client", "REQUIRED"', '"oracle.net.encryption_types_client", "( AES256 )"', '"oracle.net.crypto_checksum_client", "REQUIRED"', '"oracle.net.crypto_checksum_types_client", "( SHA256 )"'):
        if need not in ex: fail("MIGRATION", "bootstrap/Exec.java lost %s: the driver session must REQUIRE AES256 and SHA256 itself (the thin driver otherwise accepts whatever the server settles on, clear text included)" % need)
    for need in ("return 3;", "return bad(", "pw.endsWith(\"\\r\\n\")", "secret file is empty", "secret file holds more than one line"):
        if need not in ex: fail("MIGRATION", "bootstrap/Exec.java lost %r (distinct exit codes: 2 refused input, 3 could not connect, 1 statement failed; the secret file's one trailing line end is stripped, an empty or multi-line value refused)" % need)
    for need in ("catch (Throwable t)", "phase = 3;", "phase = 1;", "rc = phase;"):
        if need not in ex: fail("MIGRATION", "bootstrap/Exec.java lost %r (the exit code of an unexpected exception follows the PHASE: 2 reading input, 3 connecting, 1 only inside the statement loop)" % need)
    if not re.search(r'return 3;', ex[ex.index("could not connect"):] if "could not connect" in ex else ""): fail("MIGRATION", "bootstrap/Exec.java: a connection failure must exit 3, not 1")
    for need in ('[ "$rc" -eq 2 ] || [ "$rc" -eq 3 ]', "DELETE FROM app_meta.schema_migrations WHERE version = %d AND state = 'started'", "did not run (executor exit"):
        if need not in ms: fail("MIGRATION", "bootstrap/migrate.sh lost %r (exit 2/3 mean nothing ran: the started row is removed; exit 1 and any other code keep it)" % need)
    for bad_ in ("executeBatch", "addBatch", "getenv", "getProperty(\"password", "split(", "replace(\"&\"", "prepareCall", "nativeSQL"):
        if bad_ in exn.replace(".replace(pw,", ""): fail("MIGRATION", "bootstrap/Exec.java uses %r: the executor must send each statement unchanged, with the credential read from the file only" % bad_)
    if re.search(r"\bsqlplus\b|\bora_r\b|\bora\b\s+app_migrator[^\n]*<\s*\"?\$f|cat \"\$f\"", re.sub(r"(?m)^\s*#.*$", "", ms.replace("take_lock()", "take_lock()"))) and "sqlplus -S -L /nolog" not in ms: fail("MIGRATION", "migrate.sh hands a migration to SQL*Plus")
    if re.search(r"\bora_r\b", lb + ms) or "-R 3" in lb + ms or re.search(r"(?m)^\s*mig\(\)", ms): fail("MIGRATION", "the SQL*Plus migration path (ora_r, -R 3, mig()) is back: migrations are executed by bootstrap/Exec.java only")
    ledg = rdo("bootstrap/ledger.sql", "MIGRATION")
    if "checksum" not in ledg or "state" not in ledg: fail("MIGRATION", "ledger.sql needs checksum and state columns")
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
        if "QUOTA" not in m.group(2) and m.group(1) not in ("APP_LEDGER", "APP_RW", "APP_RO", "ORA_MONITOR", "APP_OBS"): fail("ROLE", "account %s has no explicit QUOTA" % m.group(1))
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
    for need in ("grep -qx 'ACL-DONE accounts=7'", "ACL-FAIL", "rc", "exit 1"):
        if need not in ash: fail("ACL-CHECK", "acl-check.sh lost %r (it must pass only on a positive end marker)" % need)
    for need in ("dba_sys_privs", "dba_role_privs", "dba_tab_privs", "UNION SELECT username, 'PUBLIC', 'PUBLIC' FROM accts", "closure", "admin_option", "SELECT 'APP_OBS'", "LIKE '%ANY%'", "UNLIMITED TABLESPACE"):
        if need not in asq: fail("ACL-CHECK", "acl-check.sql lost %r" % need)
    for p in DANGEROUS:
        if "'%s'" % p not in asq: fail("ACL-CHECK", "acl-check.sql does not list %s among the dangerous packages" % p)
        hlist = re.search(r"odcivarchar2list\(([^)]*)\)", rdo("bootstrap/20-hardening.sql", "ACL-CHECK"))
        if not hlist or "'%s'" % p not in hlist.group(1): fail("ACL-CHECK", "20-hardening.sql does not revoke %s from PUBLIC (it is not in the revoke loop's list)" % p)

    # ---------- ACCOUNTS (inside ACL-CHECK) ----------
    hd = rdo("bootstrap/20-hardening.sql", "ACL-CHECK"); ini = rdo("bootstrap/init.sh", "ACL-CHECK")
    for need in ("ALTER USER pdbadmin ACCOUNT LOCK", "ALTER USER system ACCOUNT LOCK", "app_obs.failed_logons_5m", "app_obs.account_state", "-20010", "HTTPURITYPE", "UTL_RECOMP.RECOMP_SERIAL"):
        if need not in hd: fail("ACL-CHECK", "20-hardening.sql lost %r (PDBADMIN/SYSTEM stay locked; the monitor reads the audit trail through the narrow view; the PUBLIC revokes are re-verified)" % need)
    if "ALTER USER system ACCOUNT LOCK CONTAINER=ALL" not in ini: fail("ACL-CHECK", "init.sh does not lock SYSTEM in the root")
    if "ROOT-OPEN" not in ash or "ROOT-DONE" not in ash: fail("ACL-CHECK", "acl-check.sh lost the CDB-root account audit")
    if "NOT IN ('SYS','APP_MIGRATOR','APP_LEDGER','APP_RW','APP_RO','ORA_MONITOR')" not in asq: fail("ACL-CHECK", "acl-check.sql lost the OPEN-account allow list")
    if "unified_audit_trail" in rdo("bootstrap/10-roles.sql", "ACL-CHECK").lower(): fail("ACL-CHECK", "10-roles.sql grants the audit trail (the monitor gets the narrow view only)")
    if re.search(r"(?i)unified_audit_trail", rdo("observability/metrics.toml", "METRICS")): fail("METRICS", "metrics.toml reads the base audit trail (use app_obs.failed_logons_5m)")
    if "seconds_in_wait" in rdo("observability/metrics.toml", "METRICS"): fail("METRICS", "metrics.toml uses seconds_in_wait (deprecated; use wait_time_micro)")
    # ---------- BACKUP (inside ROLE) ----------
    bks = rdo("bootstrap/backup.sh", "ROLE")
    for need in ("flashback_scn=$scn", "get_system_change_number", "userid=\"/ as sysdba\"", "remap_schema=APP_MIGRATOR:$n", "exp=$(do_export)", "do_restore \"$f\""):
        if need not in bks: fail("ROLE", "backup.sh lost %r (a consistent export, OS-authenticated restore, a drill that restores the module's own export)" % need)
    # ---------- MIGRATION BOUNDARY (inside MIGRATION) ----------
    ms2 = re.search(r"\n  migrate:\n(.*?)(?=\nvolumes:)", comp, flags=re.S); mg = ms2.group(1) if ms2 else ""
    if not mg: fail("MIGRATION", "compose.yml has no `migrate` service: migrations must run in a client container that is not the server (another OS user, network only)")
    else:
        if not re.search(r'user:\s*"?1000:1000"?', mg): fail("MIGRATION", "the migrate service must run as a non-oracle OS user (1000:1000), or `CONNECT / AS SYSDBA` works again")
        if "oracle_sys_password" in mg or "oracle_pwd" in mg: fail("MIGRATION", "the migrate service must not hold the SYS secret")
        if "oracle-data" in mg or "/backup" in mg or "/run/ora" in mg: fail("MIGRATION", "the migrate service must not mount the data volume, /backup or the bootstrap's tmpfs")
        if not re.search(r"read_only:\s*true", mg) or "bootstrap/migrate.sh" not in mg: fail("MIGRATION", "the migrate service must be read-only and run bootstrap/migrate.sh")
    if re.search(r"bash /bootstrap/migrate\.sh|\bmigrate\.sh\b", re.sub(r"(?m)^\s*#.*$", "", rdo("bootstrap/init.sh", "MIGRATION"))): fail("MIGRATION", "init.sh runs the migrations inside the server container (the oracle user there can CONNECT / AS SYSDBA)")
    if "connMaxLifetime: 1m" not in rdo("bootstrap/exporter-config.sh", "METRICS"): fail("METRICS", "exporter-config.sh lost connMaxLifetime: pooled sessions survive a locked account and oracledb_up stays 1")
    if "PASSWORD_LIFE_TIME UNLIMITED" not in rdo("bootstrap/10-roles.sql", "ROLE"): fail("ROLE", "10-roles.sql: service accounts need PASSWORD_LIFE_TIME UNLIMITED (an expiry is a silent outage a year later)")
    if "/run/ora:" not in comp or "RUNDIR=${ORA_RUNDIR:-/run/ora}" not in rdo("bootstrap/init.sh", "SECRETS") or "${ORA_RUNDIR:-/run/ora}" not in rdo("bootstrap/backup.sh", "SECRETS"): fail("SECRETS", "the password file and the Data Pump parameter file must live on the /run/ora tmpfs")
    # ---------- ENV (inside SECRETS) ----------
    for rel in ("bootstrap/init.sh", "bootstrap/lib.sh"):
        t = rdo(rel, "SECRETS")
        if re.search(r"export\s+ORA_(DEFINES|SECRETS)\b|ORA_SECRETS=|\bORA_DEFINES=", t): fail("SECRETS", "%s puts the bootstrap passwords in an environment variable (use ORA_DEFINES_FILE)" % rel)
    if "ORA_DEFINES_FILE" not in rdo("bootstrap/init.sh", "SECRETS"): fail("SECRETS", "init.sh does not pass the passwords through ORA_DEFINES_FILE")
    if re.search(r"ENABLE_ARCHIVELOG:\s*\"?true", comp): fail("HARDENING", "compose.yml turns ARCHIVELOG on: nothing deletes archives here, the recovery area fills and every write stops on ORA-00257 (README, Backup)")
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
        for b in [b for b in blocks if b.strip() != "[]"]:   # one finding per firing entry that lacks the rule's severity (wrong, omitted, null, ~); key order free
            for ent in re.split(r"\n\s*- (?=exp_)", b)[1:]:
                lab = re.match(r"exp_labels:[ \t]*\n((?:[ \t]+\w+:[^\n]*\n?)+)", ent)
                if not lab or not re.search(r"(?m)^\s*severity:\s*%s\s*$" % re.escape(sev), lab.group(1)): fail("ALERT-TEST", "%s: a firing exp_alerts entry does not carry the rule's severity (%s) in exp_labels" % (name, sev))
        for b in fires:
            for a in ("summary", "description", "runbook"):
                if a + ":" not in b: fail("ALERT-TEST", "%s: a firing case does not assert the %s annotation" % (name, a))
    for an_, b_ in re.findall(r"(?s)alertname: (\w+)\n\s+exp_alerts:(.*?)(?=\n\s{6}- eval_time|\n  - interval|\Z)", tests):   # a firing entry naming an alert with no rule: its own finding, never a severity one
        if an_ not in {a_[0] for a_ in alerts} and b_.strip() != "[]":
            for ent in re.split(r"\n\s*- (?=exp_)", b_)[1:]: fail("ALERT-TEST", "exp_alerts names an alert with no rule: %s" % an_)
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
    # ---------- MAKEFILE ----------
    mk = rdo("Makefile", "MAKEFILE")
    def target(name):
        m = re.search(r"(?m)^%s:([^\n]*)\n((?:\t[^\n]*\n|[ \t]*\n)*)" % re.escape(name), mk + "\n")
        return (m.group(1), m.group(2)) if m else None
    cf, vf, ts = target("check-fast"), target("verify"), target("test")
    if not cf or "oracle-check.sh" not in cf[1]: fail("MAKEFILE", "Makefile: check-fast must run $(SCRIPTS)/oracle-check.sh (otherwise a generated repo's CI leg runs nothing)")
    if not vf or "check-fast" not in vf[0] or "oracle-selftest.sh" not in vf[1]: fail("MAKEFILE", "Makefile: verify must depend on check-fast and run the selftest")
    if not ts or "oracle-live.sh" not in ts[1]: fail("MAKEFILE", "Makefile: test must run $(SCRIPTS)/oracle-live.sh (the opt-in live lane)")
    for nm, t in (("check-fast", cf), ("verify", vf)):
        if t and (re.search(r"(?<![\w-])test(?![\w-])", t[0]) or "oracle-live" in t[1] or "ORACLE_LIVE" in t[1]): fail("MAKEFILE", "Makefile: %s must not depend on or run the live lane (opt-in, never in CI)" % nm)
    if "NEVER in CI" not in mk: fail("MAKEFILE", "Makefile: the comment above `test` must say the live lane is NEVER in CI")
    if "SCRIPTS ?= ../scripts" not in mk: fail("MAKEFILE", "Makefile: SCRIPTS ?= ../scripts (the assembled layout)")
    # ---------- REPO-YAML ----------
    if os.path.isfile(R + "/repo.yaml"):
        try: ry = rd(R + "/repo.yaml")
        except OSError as e: ry = ""; fail("REPO-YAML", "repo.yaml is unreadable: %s" % e.strerror)
        m = re.search(r"(?m)^units:[ \t]*(.*)$", ry); ok_unit = False
        if m:
            body = re.split(r"(?m)^[^ \t\n-]", ry[m.end():])[0]
            for ent in re.split(r"(?m)^[ \t]*-[ \t]*", m.group(1) + "\n" + body):
                kv = dict(re.findall(r"(\w+):[ \t]*\"?([A-Za-z0-9_./-]+)\"?", ent))
                if kv.get("id") == "oracle" and kv.get("kind") == "database" and kv.get("language") == "oracle" and kv.get("path") == "oracle": ok_unit = True
        if not ok_unit: fail("REPO-YAML", "repo.yaml has no unit id oracle, kind database, language oracle, path oracle")
    # ---------- LIVE-LANE ----------
    if os.path.isfile(R + "/scripts/oracle-live.sh"):
        lv = rd(R + "/scripts/oracle-live.sh")
        for need in ("ORACLE_LIVE", "image.lock", "--cidfile", "[0-9a-f]{64}", "docker rm -f \"$id\"", "on_signal", "kill -s TERM", "mktemp -d", "run_fg"):
            if need not in lv: fail("LIVE-LANE", "scripts/oracle-live.sh lost %r (the reviewed container pattern)" % need)
        if re.search(r"docker (rm|stop|kill)[^\n]*(--name|\$name|\"\$P)", lv) or re.search(r"docker rm -f [^\"$]", lv): fail("LIVE-LANE", "scripts/oracle-live.sh removes a container by name (remove by validated id only)")
        for need in (r"--privileged", r"docker\.sock", r"docker (run|create)[^\n]* -p ", r"--publish"):
            if re.search(need, lv): fail("LIVE-LANE", "scripts/oracle-live.sh uses %s" % need)
        # the opt-in gate refuses BEFORE anything else (first statement after the shell options): a run without the opt-in makes no scratch dir, installs no trap, runs no program
        cl_ = [l_ for l_ in lv.split("\n") if l_.strip() and not l_.lstrip().startswith("#")]
        gi_ = [i for i, l_ in enumerate(cl_) if l_.startswith('[ "${ORACLE_LIVE:-}" = 1 ] || ')]
        if len(gi_) != 1 or gi_[0] < 1 or cl_[gi_[0] - 1].strip() != "set -uo pipefail" or not cl_[gi_[0]].rstrip().endswith("exit 3; }"): fail("LIVE-GATE", "oracle-live.sh: the ORACLE_LIVE=1 gate must be the first statement after `set -uo pipefail` (one line, column 0, `= 1`, ending in exit 3)")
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
