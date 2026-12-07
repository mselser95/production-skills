#!/usr/bin/env bash
# cassandra-check.sh - hermetic static gate for the Apache Cassandra module (bash + python3 only; no docker, no network).
#   cassandra-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]
# One `FAIL <RULE>: ...` line per finding; exit 1 if any, else `FAIL 0`. Every check PARSES (a strict YAML subset, the CQL token stream
# of bootstrap/cqlclass.py) and enforces an ALLOWLIST that fails closed. Rules:
#   (--batch FILE: lines "ROOT<TAB>MANIFEST<TAB>ONLY", one process checks them all: the selftest's speed path)
#   MODULE-JSON (with --manifest only: the assembler never ships module.json), MISSING, TABLE, TREE, IMAGE-PIN, COMPOSE, CONF, CLASSIFIER, ROLE,
#   MIGRATION, QUERY, OBS, SECRETS, SHELL, DOCS.
# One settings table (conf/settings.table) feeds this check AND the live read-back; one classifier file (bootstrap/cqlclass.py) feeds this check
# AND the migration runner; grants.table / denials.table / settings.table are pinned by checksum as a whole.
set -euo pipefail
R=$(cd "$(dirname "$0")/.." && pwd); MANIFEST=0; ONLY=""; BATCH=""
while [ "$#" -gt 0 ]; do case $1 in
  --root) [ "$#" -ge 2 ] || { echo "usage: cassandra-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]" >&2; exit 2; }; R=$(cd "$2" && pwd); shift 2;;
  --manifest) MANIFEST=1; shift;;
  --only) [ "$#" -ge 2 ] || exit 2; ONLY=$2; shift 2;;
  --batch) [ "$#" -ge 2 ] || exit 2; BATCH=$2; shift 2;;
  *) echo "usage: cassandra-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]" >&2; exit 2;;
esac; done
PYARGS=("$R" "$MANIFEST" "$ONLY"); [ -z "$BATCH" ] || PYARGS=(--batch "$BATCH")
exec python3 -I - "${PYARGS[@]}" <<'PY'
import sys
def _main(R, MANIFEST, ONLY):
    import json, os, re, hashlib, importlib.util, datetime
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

    U = R + "/cassandra"; O = U + "/observability"
    fails = []
    def fail(rule, msg):
        if not ONLY or rule == ONLY: fails.append("FAIL %s: %s" % (rule, msg))
    def rel(p): return p[len(R)+1:]
    def rd(p):
        try: return open(p, encoding="utf-8", errors="replace").read()
        except OSError: fail("MISSING", rel(p)); return ""
    def table(p, n):
        rows = []
        for l in rd(p).splitlines():
            if l.strip() and not l.lstrip().startswith("#"):
                c = [x.strip() for x in l.split("|", n - 1)]
                if len(c) != n: fail("TABLE", "%s: a row needs %d columns: %s" % (rel(p), n, l))
                else: rows.append(c)
        return rows
    def pin(p):
        return hashlib.sha256("\n".join(" ".join(l.split()) for l in rd(p).splitlines() if l.strip() and not l.lstrip().startswith("#")).encode()).hexdigest()
    def lock(p):
        d = {}
        for l in rd(p).splitlines():
            if l.strip() and not l.lstrip().startswith("#") and " = " in l:
                k, v = l.split(" = ", 1); d[k.strip()] = v.strip()
        return d
    def ylo(p, rule="CONF"):
        try: return yaml_load(rd(p))
        except YErr as e: fail(rule, "%s: %s" % (rel(p), e)); return {}
    sys.dont_write_bytecode = True
    def load(name, path):
        try:
            sp = importlib.util.spec_from_file_location(name, path); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m); return m
        except Exception as e:
            fail("MISSING", "cannot load %s: %r" % (rel(path), e)); return None
    SETTINGS_SHA = "e35a5e2b8d2b958749316cc7278858efcc1e8d71120f8a6063842a18d5c85b93"; GRANTS_SHA = "2325c6139cd58b8431c1832320323bc9691fcd7ba039036d5fc8f1e4d65896af"; DENIALS_SHA = "9454551b3a36f84321b1941dd57baa0cd2cec1c6db851b24c4b30cf91666d85d"
    REQUIRED = ["cassandra/.gitignore", "cassandra/CLIENT.md", "cassandra/Makefile", "cassandra/README.md", "cassandra/compose.yml", "cassandra/compose.observability.yml",
      "cassandra/image.lock", "cassandra/conf/cassandra.yaml", "cassandra/conf/settings.table", "cassandra/conf/grants.table", "cassandra/conf/denials.table",
      "cassandra/conf/jmx_exporter.yml", "cassandra/conf/jmxremote.access", "cassandra/bootstrap/cqlclass.py", "cassandra/bootstrap/migrate.sh", "cassandra/bootstrap/10-roles.cql",
      "cassandra/bootstrap/20-drop-default.cql", "cassandra/gates/query_check.py", "cassandra/gates/classifier.cases", "cassandra/observability/RUNBOOK.md",
      "cassandra/observability/required-metrics.txt", "cassandra/observability/image.lock", "cassandra/observability/alerts/cassandra.rules.yml",
      "cassandra/observability/alerts/cassandra.rules.test.yml", "cassandra/schemas/indexes.json", "scripts/cassandra-check.sh", "scripts/cassandra-live.sh",
      "scripts/tests/cassandra-selftest.sh", "scripts/tests/cassandra-live-mutants.sh", "scripts/tests/cassandra-neuter.sh"]
    for f in REQUIRED:
        if not os.path.isfile(R + "/" + f): fail("MISSING", f)

    # ---------- MODULE-JSON (only with --manifest: the assembler never ships module.json) ----------
    if MANIFEST:
        try: mj = json.loads(rd(R + "/module.json"))
        except ValueError as e: mj = {}; fail("MODULE-JSON", "not JSON: %s" % e)
        want = {"id": "db-cassandra", "requires": [], "conflicts": [], "source": ".", "slots": {}, "unit_kind": "database",
                "placement": {"cassandra/**": "root", "scripts/**": "root"},
                "units": [{"id": "cassandra", "kind": "database", "language": "cassandra", "path": "cassandra"}]}
        if mj != want: fail("MODULE-JSON", "module.json differs from the contract (id, unit_kind, placement, one unit: kind database, language cassandra, path cassandra)")
        if os.path.basename(R) != "db-cassandra" and "SELFTEST" not in os.environ: pass

    # ---------- TREE: the unit's directory listing is an allowlist ----------
    TR = {"": (r"^(\.gitignore|CLIENT\.md|Makefile|README\.md|compose\.yml|compose\.observability\.yml|image\.lock)$", {"backups", "bootstrap", "conf", "gates", "migrations", "observability", "queries", "schemas", "secrets"}),
      "backups": (r"^(\.gitignore|README\.md)$", set()),
      "bootstrap": (r"^(10-roles\.cql|15-rotate\.cql|20-drop-default\.cql|alter-probe\.sh|backup\.sh|cqlclass\.py|dc\.sh|entrypoint\.sh|healthcheck\.sh|init\.sh|lib\.sh|migrate\.sh|probe\.sh|readback\.sh|seed\.sh|tls-init\.sh|trace-queries\.sh)$", set()),
      "conf": (r"^(cassandra\.yaml|denials\.table|grants\.table|jmx_exporter\.yml|jmxremote\.access|settings\.table)$", set()),
      "gates": (r"^(query_check\.py|classifier\.cases)$", {"negative"}), "gates/negative": (r"^[a-z_]+\.cql$", set()),
      "migrations": (r"^(\d{4}_[a-z0-9_]+\.cql|README\.md)$", {"destructive"}), "migrations/destructive": (r"^README\.md$", set()),
      "observability": (r"^(RUNBOOK\.md|image\.lock|required-metrics\.txt|external-metrics\.txt)$", {"alerts"}),
      "observability/alerts": (r"^cassandra\.rules(\.test)?\.yml$", set()),
      "queries": (r"^[a-z_]+\.cql$", set()), "schemas": (r"^indexes\.json$", set()),
      "secrets": (r"^(\.gitignore|README\.md|cassandra_[a-z0-9_]+(\.example)?)$", set())}
    for dp, dn, fn in os.walk(U):
        rp = os.path.relpath(dp, U); rp = "" if rp == "." else rp
        if rp not in TR: fail("TREE", "unexpected directory %s" % rp); continue
        rx, dirs = TR[rp]
        for d in dn:
            if d not in dirs: fail("TREE", "unexpected directory %s/%s" % (rp, d))
            if os.path.islink(os.path.join(dp, d)): fail("TREE", "symlink %s/%s" % (rp, d))
        for f in fn:
            if os.path.islink(os.path.join(dp, f)): fail("TREE", "symlink %s/%s" % (rp, f))
            if not re.match(rx, f): fail("TREE", "unexpected file %s/%s (compose and the engine read every file they find; the listing is an allowlist)" % (rp, f))

    # ---------- IMAGE-PIN ----------
    lk = lock(U + "/image.lock"); olk = lock(O + "/image.lock")
    for L, keys, nm in ((lk, ("cassandra",), "image.lock"), (olk, ("exporter", "prometheus"), "observability/image.lock")):
        for k in keys:
            t, d = L.get(k + ".tag", ""), L.get(k + ".digest", "")
            if not re.match(r"^sha256:[0-9a-f]{64}$", d): fail("IMAGE-PIN", "%s %s.digest is not an index digest" % (nm, k))
            if not t or (t == "latest" and k == "cassandra") or not re.match(r"^[A-Za-z0-9._-]+$", t): fail("IMAGE-PIN", "%s %s.tag %r is not a pinned tag" % (nm, k, t))
        v = L.get("verified_utc", "")
        try:
            age = (datetime.date.today() - datetime.date.fromisoformat(v)).days
            if age > 365: fail("IMAGE-PIN", "%s verified_utc is %d days old (> 365)" % (nm, age))
        except ValueError: fail("IMAGE-PIN", "%s verified_utc missing or not a date" % nm)
    if not re.match(r"^5\.\d+\.\d+$", lk.get("cassandra.tag", "")): fail("IMAGE-PIN", "cassandra.tag must be a 5.x.y patch release")
    if lk.get("cassandra.image") != "cassandra": fail("IMAGE-PIN", "cassandra.image must be the official `cassandra` image")
    mk = rd(U + "/Makefile")
    if "observability/image.lock" not in mk or "cassandra-check.sh" not in mk or "cassandra-selftest.sh" not in mk or "test rules" not in mk: fail("IMAGE-PIN", "Makefile must read observability/image.lock and run the check, the selftest and promtool test rules")

    # ---------- COMPOSE: parse, then allowlist every key ----------
    def mem_mb(v):
        m = re.match(r"^(\d+)([mMgG])$", str(v))
        return int(m.group(1)) * (1024 if m.group(2) in "gG" else 1) if m else None
    SVC_KEYS = {"image", "user", "entrypoint", "command", "environment", "ports", "volumes", "tmpfs", "read_only", "cap_drop", "security_opt", "cpus", "mem_limit", "memswap_limit", "pids_limit", "healthcheck", "secrets", "profiles", "network_mode", "depends_on"}
    ENV_OK = {"MAX_HEAP_SIZE", "HEAP_NEWSIZE", "HOME", "CASSANDRA_LOG_DIR", "CQL_HISTORY", "SSL_CERTFILE"}
    MOUNT_OK = {"./bootstrap/entrypoint.sh:/bootstrap/entrypoint.sh:ro", "./bootstrap/healthcheck.sh:/bootstrap/healthcheck.sh:ro", "./conf/cassandra.yaml:/conf/cassandra.yaml:ro", "./conf/jmxremote.access:/conf/jmxremote.access:ro",
      "./bootstrap:/bootstrap:ro", "./migrations:/migrations:ro", "./schemas:/schemas:ro", "./queries:/queries:ro", "./observability:/obs:ro", "./conf:/conf:ro", "cassandra-data:/var/lib/cassandra", "${CASSANDRA_BACKUP_DIR:-./backups}:/backups"}
    IMG = re.compile(r"^([a-z0-9./_-]+):([A-Za-z0-9._-]+)@(sha256:[0-9a-f]{64})$")
    secrets_used = set(); heap = None; cass_mem = None
    for fn_, expect in (("compose.yml", {"cassandra", "tools"}), ("compose.observability.yml", {"exporter"})):
        cp = U + "/" + fn_; cy = ylo(cp, "COMPOSE")
        if not isinstance(cy, dict): continue
        for k in cy:
            if k not in ("services", "volumes", "secrets"): fail("COMPOSE", "%s: top-level key %r is outside the allowlist (include/extends/networks/configs are refused)" % (fn_, k))
        svcs = cy.get("services") or {}
        if set(svcs) != expect: fail("COMPOSE", "%s: services %s, expected exactly %s" % (fn_, sorted(svcs), sorted(expect)))
        for sn, sv in svcs.items():
            if not isinstance(sv, dict): fail("COMPOSE", "%s: service %s is not a map" % (fn_, sn)); continue
            for k in sv:
                if k not in SVC_KEYS: fail("COMPOSE", "%s: %s: key %r is outside the allowlist" % (fn_, sn, k))
            m = IMG.match(str(sv.get("image", "")))
            want_lock = lk if sn in ("cassandra", "tools") else olk
            key = "cassandra" if sn in ("cassandra", "tools") else "exporter"
            if not m or m.group(3) != want_lock.get(key + ".digest") or m.group(2) != want_lock.get(key + ".tag") or m.group(1) != want_lock.get(key + ".image"):
                fail("IMAGE-PIN", "%s: %s image %r must equal the lock (%s:%s@%s)" % (fn_, sn, sv.get("image"), want_lock.get(key + ".image"), want_lock.get(key + ".tag"), want_lock.get(key + ".digest")))
            u = str(sv.get("user", ""))
            if not re.match(r"^\d+:\d+$", u) or u.split(":")[0] == "0" or u.split(":")[1] == "0": fail("COMPOSE", "%s: %s must run as a numeric non-root user (got %r)" % (fn_, sn, u))
            if sv.get("read_only") is not True: fail("COMPOSE", "%s: %s needs read_only: true" % (fn_, sn))
            if sv.get("cap_drop") != ["ALL"]: fail("COMPOSE", "%s: %s needs cap_drop: [ALL]" % (fn_, sn))
            if "no-new-privileges:true" not in (sv.get("security_opt") or []): fail("COMPOSE", "%s: %s needs no-new-privileges:true" % (fn_, sn))
            for lim in ("mem_limit", "cpus", "pids_limit"):
                if lim not in sv: fail("COMPOSE", "%s: %s has no %s" % (fn_, sn, lim))
            nm = sv.get("network_mode")
            if nm is not None and nm != "service:cassandra": fail("COMPOSE", "%s: %s network_mode %r (only service:cassandra: JMX stays inside the namespace)" % (fn_, sn, nm))
            if sn != "cassandra" and nm != "service:cassandra": fail("COMPOSE", "%s: %s must share the database's network namespace" % (fn_, sn))
            for p in sv.get("ports") or []:
                if not isinstance(p, str) or not re.match(r"^127\.0\.0\.1:(\$\{CASSANDRA_PORT:-9042\}|\d+):9042$", p): fail("COMPOSE", "%s: %s publishes %r (only 127.0.0.1 -> 9042; JMX and gossip are never published)" % (fn_, sn, p))
            env = sv.get("environment") or {}
            if not isinstance(env, dict): fail("COMPOSE", "%s: %s environment must be a map" % (fn_, sn)); env = {}
            for k, v in env.items():
                if k not in ENV_OK: fail("COMPOSE", "%s: %s env %s is outside the allowlist %s" % (fn_, sn, k, sorted(ENV_OK)))
            if sn == "cassandra":
                heap = mem_mb(env.get("MAX_HEAP_SIZE", "")); cass_mem = mem_mb(sv.get("mem_limit", ""))
                if "HEAP_NEWSIZE" not in env: fail("COMPOSE", "cassandra: HEAP_NEWSIZE must be explicit")
                hc = sv.get("healthcheck")
                if not isinstance(hc, dict) or not hc.get("test"): fail("COMPOSE", "cassandra needs a healthcheck")
            for v in sv.get("volumes") or []:
                if not isinstance(v, str) or v not in MOUNT_OK: fail("COMPOSE", "%s: %s mount %r is outside the allowlist (long syntax and unlisted sources are refused)" % (fn_, sn, v))
            for s_ in sv.get("secrets") or []: secrets_used.add(s_)
            for st in ystrings(sv):
                if re.search(r"(?i)(passw(or)?d|pwd|secret|token)\s*=\s*\S|\s-p\S|--password", st) and "_password" not in st.split("=")[0]: fail("COMPOSE", "%s: %s: a credential appears in a string: %r" % (fn_, sn, st[:60]))
        for s_, sd in (cy.get("secrets") or {}).items():
            if not isinstance(sd, dict) or set(sd) != {"file"} or not str(sd["file"]).startswith("${CASSANDRA_SECRETS_DIR:-./secrets}/"): fail("COMPOSE", "%s: secret %s must be a file under ${CASSANDRA_SECRETS_DIR:-./secrets}/" % (fn_, s_))
        if fn_ == "compose.yml":
            dv = set((cy.get("volumes") or {}).keys())
            if dv != {"cassandra-data"}: fail("COMPOSE", "named volumes %s" % sorted(dv))
            undefined = secrets_used - set((cy.get("secrets") or {}).keys())
            if undefined: fail("COMPOSE", "secrets used but not defined: %s" % sorted(undefined))
    if heap is None or cass_mem is None or heap * 2 > cass_mem: fail("COMPOSE", "heap (%s MB) must be at most 50%% of the database memory limit (%s MB)" % (heap, cass_mem))

    # ---------- CONF: the allowlist over the PARSED yaml, rows from settings.table ----------
    cy_ = ylo(U + "/conf/cassandra.yaml")
    flat = {}
    def flatten(d, pre=""):
        for k, v in d.items():
            kk = pre + k
            if isinstance(v, dict): flatten(v, kk + ".")
            else: flat[kk] = v
    if isinstance(cy_, dict): flatten(cy_)
    srows = table(U + "/conf/settings.table", 3)
    if pin(U + "/conf/settings.table") != SETTINGS_SHA: fail("CONF", "conf/settings.table differs from its pinned checksum (a row was added, removed or changed; update the pin in the check deliberately)")
    INFRA = {"cluster_name", "num_tokens", "partitioner", "endpoint_snitch", "listen_address", "broadcast_address", "rpc_address", "broadcast_rpc_address", "seed_provider", "data_file_directories", "commitlog_directory",
      "saved_caches_directory", "hints_directory", "cdc_enabled", "commitlog_sync", "commitlog_sync_period", "roles_validity", "permissions_validity", "credentials_validity", "client_encryption_options.accepted_protocols",
      "auto_snapshot", "file_cache_size", "memtable_heap_space", "memtable_offheap_space", "key_cache_size", "counter_cache_size", "networking_cache_size", "concurrent_compactors", "concurrent_reads", "concurrent_writes"}
    allowed = INFRA | {r[0] for r in srows}
    for k in flat:
        if k not in allowed: fail("CONF", "cassandra.yaml key %s is outside the allowlist (thrift, JMX, tracing, anything else must be added deliberately to both this list and settings.table)" % k)
    def nz(v):
        if v is True: return "true"
        if v is False: return "false"
        return str(v)
    for k, want_, where in srows:
        if k not in flat: fail("CONF", "cassandra.yaml does not set %s (settings.table wants %s)"  % (k, want_))
        elif nz(flat[k]) != want_: fail("CONF", "%s is %s, settings.table wants %s" % (k, nz(flat[k]), want_))
    if flat.get("listen_address") != "@LISTEN@": fail("CONF", "listen_address must be the @LISTEN@ placeholder")
    ep = rd(U + "/bootstrap/entrypoint.sh")
    for tok in ("LOCAL_JMX=no", "jmxremote.password.file=", "jmxremote.access.file=", "java.rmi.server.hostname=127.0.0.1", "-Dcassandra.config=file://", "chmod 0400", "umask 077", "for u in monitor backup admin"):
        if tok not in ep: fail("CONF", "entrypoint.sh must contain %s (authenticated, loopback-addressed JMX; secrets 0400)" % tok)
    for tok in ("LOCAL_JMX=yes", "authenticate=false", "jmxremote.ssl=false", "-Dcassandra.jmx.local.port"):
        if tok in ep: fail("CONF", "entrypoint.sh must not contain %s" % tok)
    acc = sorted(tuple(l.split()) for l in rd(U + "/conf/jmxremote.access").splitlines() if l.strip() and not l.startswith("#"))
    if acc != [("admin", "readwrite"), ("backup", "readwrite"), ("monitor", "readonly")]: fail("CONF", "jmxremote.access must be exactly monitor readonly, backup readwrite, admin readwrite (got %s)" % acc)

    # ---------- the ONE classifier ----------
    q = load("cqlclass", U + "/bootstrap/cqlclass.py")
    qc = load("query_check", U + "/gates/query_check.py") if q else None
    ms = rd(U + "/bootstrap/migrate.sh")
    if q:
        for tok in ("python3 -I /bootstrap/cqlclass.py", "$CL classify", "$CL model", "$CL split"):
            if tok not in ms: fail("CLASSIFIER", "migrate.sh must run the shared classifier (%s)" % tok)
        if re.search(r"(?i)(\b(drop|truncate)\b.*(grep|\[\[)|(grep|\[\[).*\b(drop|truncate)\b)", re.sub(r"#.*", "", ms)): fail("CLASSIFIER", "migrate.sh carries its own statement filter: the classifier file is the only one")
        cases = []; cur = None
        for l in rd(U + "/gates/classifier.cases").splitlines():
            if l.startswith("#") and cur is None: continue
            m = re.match(r"^(normal|destructive|roles) \| (ok|refuse) \| (.*)$", l)
            if m: cur = [m.group(1), m.group(2), m.group(3)]; cases.append(cur)
            elif cur is not None: cur[2] += "\n" + l
        if len(cases) < 55: fail("CLASSIFIER", "gates/classifier.cases holds %d cases (need >= 55 and both directions)" % len(cases))
        for lane, exp, text in cases:
            try: q.classify_text(text, lane); got = "ok"
            except q.Refuse: got = "refuse"
            if got != exp: fail("CLASSIFIER", "%s lane: expected %s for: %s" % (lane, exp, text.replace("\n", " ")[:90]))

    # ---------- ROLE: the roles lane parsed, compared with grants.table (set equality) ----------
    if q:
        grows = table(U + "/conf/grants.table", 5)
        if pin(U + "/conf/grants.table") != GRANTS_SHA: fail("ROLE", "conf/grants.table differs from its pinned checksum")
        wantr = {r[0]: (r[1].lower(), r[2].lower()) for r in grows}; wantg = {(r[0], r[3], r[4]) for r in grows if r[3] != "-"}
        haver, haveg, pws, dropped, ks = {}, set(), {}, False, {}
        for bf in sorted(f for f in os.listdir(U + "/bootstrap") if f.endswith(".cql")):
            try: ss = q.classify_text(rd(U + "/bootstrap/" + bf), "roles")
            except q.Refuse as e: fail("ROLE", "bootstrap/%s: %s" % (bf, e)); continue
            for s in ss:
                k = s["kind"]
                if k == "create_role":
                    haver[s["role"]] = (str(s["login"]).lower(), str(s["superuser"]).lower()); pws[s["role"]] = s["pw"]
                    if s["role"] != "admin" and s["dcs"] != ["datacenter1"]: fail("ROLE", "role %s must be limited to ACCESS TO DATACENTERS {'datacenter1'}" % s["role"])
                elif k == "alter_role":
                    if pws.get(s["role"]) not in (None, s["pw"]): fail("ROLE", "rotation of %s uses a different secret than its creation" % s["role"])
                elif k == "grant": haveg.add((s["role"], s["perm"], s["res"]))
                elif k == "drop_default_role": dropped = True
                elif k == "create_keyspace":
                    ks[s["ks"]] = s["dcs"]
                    if s["dcs"] != {"datacenter1": 1}: fail("ROLE", "keyspace %s replication %s: a single node uses {'datacenter1': 1}" % (s["ks"], s["dcs"]))
        if haver != wantr: fail("ROLE", "roles created %s differ from conf/grants.table %s" % (sorted(haver.items()), sorted(wantr.items())))
        for g in sorted(wantg - haveg): fail("ROLE", "grant in grants.table but not granted by the CQL: %s" % (g,))
        for g in sorted(haveg - wantg): fail("ROLE", "EXTRA grant in the CQL, not in grants.table: %s" % (g,))
        if [r for r, (l_, s_) in haver.items() if s_ == "true"] != ["admin"]: fail("ROLE", "the only superuser must be admin")
        if not dropped: fail("ROLE", "20-drop-default.cql must DROP ROLE IF EXISTS cassandra (no default superuser left usable)")
        if set(ks) != {"app", "app_ledger"}: fail("ROLE", "keyspaces created %s" % sorted(ks))
        comp = rd(U + "/compose.yml")
        for r_, name in pws.items():
            if not os.path.isfile(U + "/secrets/cassandra_%s_password.example" % name) or ("cassandra_%s_password" % name) not in comp: fail("ROLE", "password secret %r of role %s has no example file or compose secret" % (name, r_))
        for dp, dn, fn in os.walk(U):
            for f in fn:
                p = os.path.join(dp, f); rp = os.path.relpath(p, U)
                if rp in ("bootstrap/cqlclass.py", "gates/classifier.cases", "README.md", "observability/RUNBOOK.md", "CLIENT.md", "conf/grants.table", "conf/denials.table") or rp.startswith("secrets/") or rp.startswith("bootstrap/1") or rp.startswith("bootstrap/20"): continue
                if re.search(r"(?im)^[^#\n]*\b(grant|revoke|create\s+role|alter\s+role|drop\s+role)\b", rd(p)) and not rp.endswith(".cql") or (rp.endswith(".cql") and re.search(r"(?i)\b(grant|revoke|create\s+role|alter\s+role|drop\s+role)\b", re.sub(r"--[^\n]*", "", rd(p)))):
                    fail("ROLE", "privilege CQL outside bootstrap/*.cql: %s" % rp)
        dn_ = table(U + "/conf/denials.table", 3)
        if pin(U + "/conf/denials.table") != DENIALS_SHA: fail("ROLE", "conf/denials.table differs from its pinned checksum")
        if len(dn_) < 12: fail("ROLE", "conf/denials.table holds %d rows" % len(dn_))

    # ---------- MIGRATION: the same classifier + schema form rules ----------
    model = {}
    if q:
        try: model = q.build_model(U + "/migrations")
        except q.Refuse as e: fail("MIGRATION", str(e))
        if not model: fail("MIGRATION", "no tables")
        for t, m_ in model.items():
            o_ = m_["opts"]
            if "compaction" not in o_ or "comment" not in o_: fail("MIGRATION", "%s: state the compaction class (with the reason in the comment option)" % t)
            if m_["ck"] and "clustering_order" not in o_: fail("MIGRATION", "%s: a table with clustering columns declares CLUSTERING ORDER BY" % t)
            cls = o_.get("compaction", ("", {}))
            if cls[0] == "TimeWindowCompactionStrategy":
                if "default_time_to_live" not in o_ or not (1 <= o_["default_time_to_live"] <= 63072000): fail("MIGRATION", "%s: TWCS needs default_time_to_live between 1 s and 2 years (expiry is what lets whole sstables drop)" % t)
                if set(cls[1]) != {"compaction_window_unit", "compaction_window_size"}: fail("MIGRATION", "%s: TWCS needs compaction_window_unit and compaction_window_size" % t)
                if len(m_["pk"]) < 2 or not any(re.search(r"(day|month|week|hour|bucket)", c_) for c_ in m_["pk"]): fail("MIGRATION", "%s: a time-series partition key carries a time bucket column (day/month/week/hour/bucket)" % t)
            if "gc_grace_seconds" in o_ and not (3600 <= o_["gc_grace_seconds"] <= 864000): fail("MIGRATION", "%s: gc_grace_seconds %s outside 3600..864000" % (t, o_["gc_grace_seconds"]))
            if len(m_["pk"]) == 1 and m_["cols"][m_["pk"][0]] in ("boolean", "date", "timestamp") : fail("MIGRATION", "%s: a lone %s partition key is one hot partition" % (t, m_["cols"][m_["pk"][0]]))
        for f in sorted(os.listdir(U + "/migrations/destructive")) if os.path.isdir(U + "/migrations/destructive") else []:
            if f != "README.md":
                try: q.classify_text(rd(U + "/migrations/destructive/" + f), "destructive")
                except q.Refuse as e: fail("MIGRATION", "destructive/%s: %s" % (f, e))

    # ---------- QUERY ----------
    if qc and q:
        lines = []
        try: qc.run(U, False, lines.append)
        except Exception as e: fail("QUERY", "gate crashed: %r" % e)
        for l in lines:
            if l.startswith("FAIL"): fail("QUERY", l[5:])
        if not any(l.startswith("ok negative") for l in lines): fail("QUERY", "no negative fixture ran")
        if sum(1 for l in lines if l.startswith("ok negative")) < 7: fail("QUERY", "fewer than 7 negative fixtures refused")

    # ---------- OBS ----------
    req = {}; ext = {}
    for nm_, dst in (("required-metrics.txt", req), ("external-metrics.txt", ext)):
        for l in rd(O + "/" + nm_).splitlines():
            if l.strip() and not l.startswith("#"):
                a, _, c = l.partition("#"); dst[a.strip()] = c.strip()
    jx = ylo(U + "/conf/jmx_exporter.yml", "OBS"); jnames = set()
    if isinstance(jx, dict):
        if jx.get("hostPort") != "127.0.0.1:7199": fail("OBS", "jmx_exporter.yml hostPort must be 127.0.0.1:7199")
        if "password" in jx or "username" in jx or "ssl" in jx: fail("OBS", "the tracked exporter config holds no login (tls-init appends it to the secret copy)")
        for r_ in jx.get("rules") or []:
            if not isinstance(r_, dict) or r_.get("pattern") in (".*", "(.*)", None) or "name" not in r_: fail("OBS", "every exporter rule is explicit (no catch-all): %r" % (r_,)); continue
            jnames.add(r_["name"])
    alerts = ylo(O + "/alerts/cassandra.rules.yml", "OBS"); tests = ylo(O + "/alerts/cassandra.rules.test.yml", "OBS")
    rb = rd(O + "/RUNBOOK.md"); heads = {re.sub(r"[^a-z0-9 -]", "", h.lower()).replace(" ", "-") for h in re.findall(r"(?m)^#+\s+(.+?)\s*$", rb)}
    arules = []
    for g in (alerts.get("groups") if isinstance(alerts, dict) else None) or []: arules += g.get("rules") or []
    used = set(); names = set()
    for a in arules:
        n = a.get("alert"); names.add(n); an = a.get("annotations") or {}
        if (a.get("labels") or {}).get("severity") not in ("warning", "critical"): fail("OBS", "%s: severity must be warning or critical" % n)
        for k in ("summary", "description", "runbook"):
            if not an.get(k): fail("OBS", "%s: annotation %s missing" % (n, k))
        if "{{" in str(an): fail("OBS", "%s: annotations carry no templates (the rule test compares them literally)" % n)
        if str(an.get("runbook", "")).split("#")[-1] not in heads: fail("OBS", "%s: runbook anchor %r is not a heading of RUNBOOK.md" % (n, an.get("runbook")))
        for mname in re.findall(r"\b((?:cassandra|jmx)_[a-z0-9_]+)", str(a.get("expr", ""))):
            used.add(mname)
            if mname not in req and mname not in ext: fail("OBS", "%s: metric %s is in neither required-metrics.txt nor external-metrics.txt" % (n, mname))
    for r_, why in req.items():
        if r_ not in used and "dashboard-only" not in why: fail("OBS", "required metric %s is used by no alert and not marked dashboard-only" % r_)
        if not r_.startswith("jmx_") and r_ not in jnames: fail("OBS", "required metric %s has no rule in conf/jmx_exporter.yml" % r_)
    for r_ in jnames:
        if r_ not in req: fail("OBS", "exporter rule %s is not in required-metrics.txt" % r_)
    for r_ in ext:
        if r_ not in used: fail("OBS", "external metric %s is used by no alert" % r_)
    tl = (tests.get("tests") if isinstance(tests, dict) else None) or []
    if isinstance(tests, dict) and "cassandra.rules.yml" not in (tests.get("rule_files") or []): fail("OBS", "the rules test must load cassandra.rules.yml")
    def mins(s):
        m = re.match(r"^(\d+)([mh])$", str(s)); return int(m.group(1)) * (60 if m.group(2) == "h" else 1) if m else 0
    for a in arules:
        n = a.get("alert"); fire = quiet = 0
        for t in tl:
            for c_ in t.get("alert_rule_test") or []:
                if c_.get("alertname") == n:
                    ex = c_.get("exp_alerts")
                    if ex:
                        fire += 1
                        if mins(c_.get("eval_time")) < mins(a.get("for", "0m")): fail("OBS", "%s: the firing case evaluates before the `for` elapses" % n)
                        if any((e_.get("exp_annotations") or {}) != (a.get("annotations") or {}) for e_ in ex): fail("OBS", "%s: the firing case does not carry the rule's annotations" % n)
                    elif ex == []: quiet += 1
        if not fire: fail("OBS", "%s has no FIRING case in cassandra.rules.test.yml (a rules test that never fires proves nothing)" % n)
        if not quiet: fail("OBS", "%s has no quiet case" % n)
    for t in tl:
        for c_ in t.get("alert_rule_test") or []:
            if c_.get("alertname") not in names: fail("OBS", "a test names an alert that does not exist: %s" % c_.get("alertname"))
    for tok in ("tombstone", "partition", "compaction", "dropped", "hints", "gc", "disk", "schema disagreement", "read repair"):
        if tok not in rb.lower(): fail("OBS", "RUNBOOK.md must cover %s" % tok)

    # ---------- SECRETS ----------
    import subprocess
    tracked = None
    try:
        ins = subprocess.run(["git", "-C", U, "rev-parse", "--is-inside-work-tree"], capture_output=True, text=True, timeout=10)
        if ins.returncode == 0 and ins.stdout.strip() == "true":
            tracked = subprocess.run(["git", "-C", U, "ls-files", "--", "secrets"], capture_output=True, text=True, timeout=10).stdout.split()
    except Exception: tracked = None
    OKS = re.compile(r"^(\.gitignore|README\.md|[^/]+\.example)$")
    if tracked is not None:   # in a git tree a generated (ignored) secret is legitimate; a TRACKED one is not
        for t_ in tracked:
            if not OKS.match(os.path.basename(t_)): fail("SECRETS", "%s is tracked by git: only *.example, .gitignore and README.md may be committed under secrets/" % t_)
    else:
        for f_ in sorted(os.listdir(U + "/secrets")):
            if not OKS.match(f_): fail("SECRETS", "secrets/%s is not an example file (not a git tree: a real secret cannot be told from a generated one by git)" % f_)
    for pf in sorted(f for f in os.listdir(U + "/secrets") if f.endswith(".example")):
        if rd(U + "/secrets/" + pf).strip() != "PLACEHOLDER-not-a-secret-run-tls-init": fail("SECRETS", "secrets/%s must hold only the placeholder text" % pf)
    ti = rd(U + "/bootstrap/tls-init.sh")
    for tok in ("install -m 0400", "chmod 0700", "umask 077", "openssl rand -hex"):
        if tok not in ti: fail("SECRETS", "tls-init.sh must contain %s" % tok)
    for f in sorted(os.listdir(U + "/bootstrap")):
        if f.endswith(".sh"):
            for i, l in enumerate(rd(U + "/bootstrap/" + f).splitlines(), 1):
                c_ = l.split("#")[0] if not re.search(r"['\"].*#", l) else l
                if re.search(r"(?i)\b(password|passwd|pwd)=\S", c_) or re.search(r"cqlsh[^\n|]*(\s-p\s|\s-u\s|--password|--username)", c_) or re.search(r"nodetool[^\n|]*\s-pw\s", c_):
                    fail("SECRETS", "bootstrap/%s:%d: a password on argv or in the environment: %s" % (f, i, l.strip()[:80]))

    # ---------- SHELL: one compose wrapper, no bypass switch ----------
    for sp in sorted([U + "/bootstrap/" + f for f in os.listdir(U + "/bootstrap") if f.endswith(".sh")] + [R + "/scripts/cassandra-live.sh"]):
        t_ = rd(sp); b = rel(sp)
        if not t_.startswith("#!"): fail("SHELL", "%s: no shebang" % b)
        if not re.search(r"(?m)^set [-+]", t_) and not b.endswith("lib.sh"): fail("SHELL", "%s: no `set` line" % b)
        if re.search(r"\b(SKIP|BYPASS|INSECURE|NO_VERIFY|NOVERIFY|UNSAFE|FORCE|DISABLE)_[A-Z_]*\b|AGENT_GUARD", t_): fail("SHELL", "%s: a bypass environment switch (hand mutants live in scripts/tests/*-live-mutants.sh)" % b)
        if not b.endswith("dc.sh") and re.search(r"docker[ -]compose", re.sub(r"(?m)^\s*#.*$", "", t_)): fail("SHELL", "%s calls docker compose directly: bootstrap/dc.sh is the one wrapper" % b)

    # ---------- DOCS ----------
    rm = rd(U + "/README.md")
    for tok in ("Apache-2.0", "Going to 3+ nodes", "replication factor", "NetworkTopologyStrategy", "consistency", "repair", "seeds", "not transactional", "schema disagreement", "snapshot", "Known limits", "TWCS", "restore", "Guardrails do not bind superusers"):
        if tok.lower() not in rm.lower(): fail("DOCS", "README.md must document %s" % tok)
    print("\n".join(fails)); print("FAIL %d" % len(fails)); sys.exit(1 if fails else 0)

import contextlib, io
if sys.argv[1] == "--batch":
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
