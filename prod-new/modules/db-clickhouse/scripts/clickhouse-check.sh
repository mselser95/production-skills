#!/usr/bin/env bash
# clickhouse-check.sh - hermetic static gate for the db-clickhouse module (ClickHouse). No docker, no network, seconds. Allowlist-based, fails closed.
#   clickhouse-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]     (MODULE_DIR holds clickhouse/; module.json too when --manifest)
# One `FAIL <RULE>: ...` line per finding; exit 1 if any, else `FAIL 0`. XML and YAML are PARSED (never one spelling grepped).
# Rules:
#   MODULE-JSON  manifest is exactly the database/clickhouse unit, placement clickhouse/** and scripts/** (only with --manifest); REPO-YAML in an assembled repo
#   IMAGE-PIN    every image (compose, overlay, locks) is tag@sha256 digest and equals image.lock; no latest;  STALE  verified_utc within 365 days
#   HARDENING    compose files are a strict YAML subset; every key/service/volume/tmpfs/env/entrypoint/command is on an allowlist; EVERY service has
#                cap_drop ALL, read_only, no-new-privileges, cpus, mem_limit, pids_limit, a non-root user; no host network, privileged, docker.sock
#   PORTS        published ports are exactly the two TLS ports on 127.0.0.1 of the server service
#   SECRETS      no password/key/credentialed URL in the tree; compose carries no password in env or argv; examples are 0600 change-me placeholders
#   CONF         config.d/users.d XML parsed: every element on an allowlist, no duplicate (last wins), plaintext ports REMOVED, TLS ports set, no
#                passwordless account (allow_no_password 0, default account removed), conf/settings.table pinned by checksum and cross-checked
#   TLS          the ONE client-config writer (lib.sh mk_cnf) is run and its XML parsed: strict verification, 9440, mode 0600, only tcp mode; no client
#                outside it carries login or TLS options; tls-init writes 0400 files and a short-lived CA
#   ROLE         bootstrap/10-roles.sql is tokenised: every statement shape and every (privilege, target) pair is on an exact allowlist per role;
#                no GRANT OPTION, no ALL, no global grant; accounts/profiles/quotas exact; no privilege SQL in shell files
#   TREE         the unit's directory listing is an allowlist (the server reads every XML file of config.d/users.d; compose reads .env/override)
#   COMPOSE      lib.sh dc() is the only `docker compose`; proved with a fake docker under a hostile COMPOSE_* environment
#   MIGRATION    NNNN_snake.sql contiguous, ONE statement per file, an ALLOWLIST over the parsed statement: CREATE TABLE, CREATE MATERIALIZED VIEW (TO app.x,
#                reading only plain app tables), ALTER TABLE app.x with ADD COLUMN | ADD INDEX | ADD PROJECTION | MATERIALIZE INDEX | MATERIALIZE PROJECTION |
#                COMMENT COLUMN; anything else fails closed. MODIFY TTL / MODIFY COLUMN / DROP PARTITION only in a marked *_destructive.sql with a
#                '-- guard: app.<t>' line (run by an operator, refused by default). Runner keeps its refusals, lock, dirty state and guard
#   SCHEMA       parsed clause by clause: MergeTree family without parameters, PARTITION BY exactly toYYYYMM(<date column>), ORDER BY plain columns matching the
#                declared leading columns, PRIMARY KEY absent or a prefix, TTL <date column> + INTERVAL n DAY|WEEK|MONTH|YEAR DELETE with a minimum from
#                settings.table, SETTINGS only ttl_only_drop_parts/index_granularity, column types allowlisted, money columns Decimal, projection/skip index/rollup kept
#   EXPLAIN      every query has an expectation naming a primary-key prefix, projection or skip index that exists; the plan gate keeps its checks
#   LIVE         the live script reads back settings.table, runs the drill/gates, only touches its own compose project
#   CLIENT       CLIENT.md DSN requires verified TLS and timeouts; async_insert/batching/retry guidance present
#   METRICS      required-metrics.txt vs alerts vs prometheus.yml: no unknown name, no orphan;  ALERT-TEST  fire + quiet case per alert;  RUNBOOK  anchors, README topics
set -uo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
MANIFEST=0; ONLY=; BATCH=
while [ "$#" -gt 0 ]; do
  case $1 in
    --root) [ "$#" -ge 2 ] || { echo "usage: clickhouse-check.sh [--root MODULE_DIR] [--manifest]" >&2; exit 2; }; R=$(cd "$2" && pwd); shift 2;;
    --manifest) MANIFEST=1; shift;;
    --batch) [ "$#" -ge 2 ] || exit 2; BATCH=$2; shift 2;;
    --only) [ "$#" -ge 2 ] || { echo "usage: clickhouse-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]" >&2; exit 2; }; ONLY=$2; shift 2;;
    *) echo "usage: clickhouse-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]" >&2; exit 2;;
  esac
done
PYARGS=("$R" "$MANIFEST" "$ONLY"); [ -z "${BATCH:-}" ] || PYARGS=(--batch "$BATCH")
exec python3 -I - "${PYARGS[@]}" <<'PY'
import sys
def _main(R, MANIFEST, ONLY):
    import json, os, re, sys, datetime, hashlib, subprocess, tempfile, stat
    import xml.etree.ElementTree as ET
    M = R + "/clickhouse"; O = M + "/observability"
    fails = []
    def fail(rule, msg):
        if not ONLY or rule == ONLY: fails.append("FAIL %s: %s" % (rule, msg))
    def rd(p):
        try: return open(p, encoding="utf-8").read()
        except OSError: fail("MODULE-JSON" if p.endswith("module.json") else "MISSING", p[len(R)+1:]); return ""
    def lock(p):
        d = {}
        for l in rd(p).splitlines():
            if l.strip() and not l.lstrip().startswith("#") and " = " in l:
                k, v = l.split(" = ", 1); d[k.strip()] = v.strip()
        return d
    def ls(p, ext=None):
        return sorted(f for f in os.listdir(p) if ext is None or f.endswith(ext)) if os.path.isdir(p) else []
    DIG = re.compile(r"^sha256:[0-9a-f]{64}$")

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

    # ---------- SQL tokenizer ----------
    TOK = re.compile(r"""(?P<ws>\s+)|(?P<c>--(?=\s|$)[^\n]*|\#[^\n]*|/\*.*?\*/)|(?P<s>'(?:[^'\\]|\\.|'')*'|"(?:[^"\\]|\\.|"")*")|(?P<b>`(?:[^`]|``)*`)|(?P<w>@@?[A-Za-z0-9_.$]+|[A-Za-z_$][A-Za-z0-9_$]*|\d+(?:\.\d+)?)|(?P<p>.)""", re.S)
    def sql_stmts(text, where):
        if re.search(r"/\*(!|M!)", text): fail("ROLE", "%s: executable comment /*! ... */ is refused (it runs as SQL)" % where)
        out, cur = [], []
        for m in TOK.finditer(text):
            k = m.lastgroup
            if k in ("ws", "c"): continue
            t = m.group(k)
            if k == "p" and t == ";":
                if cur: out.append(cur)
                cur = []
            else: cur.append((k, t))
        if cur: out.append(cur)
        return out
    def U(t): return t[1].upper() if t[0] == "w" else t[1]
    def unq(t):
        if t[0] == "s": return t[1][1:-1].replace("''", "'")
        if t[0] == "b": return t[1][1:-1].replace("``", "`")
        return t[1]
    def acct(toks, i):
        u = unq(toks[i]); i += 1; h = "%"
        if i < len(toks) and toks[i] == ("p", "@") and i + 1 < len(toks): h = unq(toks[i+1]); i += 2
        return (u, h.lower()), i
    def accts(toks, i):
        out = []
        while i < len(toks):
            a, i = acct(toks, i); out.append(a)
            if i < len(toks) and toks[i] == ("p", ","): i += 1
            else: break
        return out, i

    # MODULE-JSON
    WANT = {"id": "db-clickhouse", "requires": [], "conflicts": [], "source": ".", "slots": {}, "unit_kind": "database",
            "placement": {"clickhouse/**": "root", "scripts/**": "root"},
            "units": [{"id": "clickhouse", "kind": "database", "language": "clickhouse", "path": "clickhouse"}]}
    # Only with --manifest: the assembler never places a module's module.json, so a generated repo has none.
    if MANIFEST:
        try:
            if json.loads(rd(R + "/module.json")) != WANT: fail("MODULE-JSON", "manifest differs from the db-clickhouse contract")
        except Exception as e: fail("MODULE-JSON", "unreadable: %s" % e)
    if os.path.isfile(R + "/repo.yaml"):
        if not re.search(r"^\s*-\s*\{\s*id:\s*\"clickhouse\",\s*kind:\s*\"database\",\s*language:\s*\"clickhouse\",\s*path:\s*\"clickhouse\"\s*\}", rd(R + "/repo.yaml"), re.M):
            fail("REPO-YAML", "repo.yaml has no unit database/database/clickhouse path clickhouse")

    # IMAGE-PIN / STALE
    il = lock(M + "/image.lock"); ol = lock(O + "/image.lock")
    for nm, d, keys in (("image.lock", il, ("clickhouse",)), ("observability/image.lock", ol, ("prometheus",))):
        for k in keys:
            if not d.get(k + ".image") or d.get(k + ".tag", "latest") in ("latest", "") or not DIG.match(d.get(k + ".digest", "")):
                fail("IMAGE-PIN", "%s: %s needs image, a non-latest tag and a sha256 digest" % (nm, k))
        try:
            age = (datetime.date.today() - datetime.date.fromisoformat(d["verified_utc"])).days
            if age > 365: fail("STALE", "%s verified_utc is %d days old" % (nm, age))
        except Exception: fail("STALE", "%s has no valid verified_utc" % nm)
    mk = rd(M + "/Makefile")
    if "observability/image.lock" not in mk or "prometheus.digest" not in mk: fail("IMAGE-PIN", "Makefile must take the promtool image from observability/image.lock")

    # ---------- compose: parse, then ALLOWLIST every key ----------
    compose_t = rd(M + "/compose.yml"); ov_t = rd(M + "/compose.observability.yml")
    docs = {}
    for nm, txt in (("compose.yml", compose_t), ("compose.observability.yml", ov_t)):
        try:
            d = yaml_load(txt)
            if not isinstance(d, dict): raise YErr("not a mapping")
            docs[nm] = d
        except (YErr, IndexError) as e:
            fail("HARDENING", "%s is outside the supported YAML subset: %s" % (nm, e)); docs[nm] = {}
    TOP_KEYS = {"compose.yml": {"name", "services", "volumes", "secrets"}, "compose.observability.yml": {"services", "secrets"}}
    SVC_KEYS = {"image", "user", "read_only", "cap_drop", "security_opt", "cpus", "mem_limit", "pids_limit", "ports", "environment", "tmpfs", "volumes", "secrets", "healthcheck", "depends_on", "restart", "entrypoint", "command", "profiles", "network_mode"}
    SVC_NEED = ("image", "user", "read_only", "cap_drop", "security_opt", "cpus", "mem_limit", "pids_limit")
    SERVICES = {"compose.yml": {"clickhouse", "bootstrap", "backup"}, "compose.observability.yml": {"prometheus"}}
    ENV_ALLOW = {"HOME": r"/tmp", "MIGRATIONS_DIR": r"/migrations"}
    ENTRYPOINTS = [["clickhouse-server", "--config-file=/etc/clickhouse-server/config.xml"], ["bash", "/bootstrap/init.sh"], ["bash", "/bootstrap/backup.sh"]]
    PROM_FLAG = re.compile(r"^--(config\.file=/etc/prometheus/prometheus\.yml|storage\.tsdb\.path=/tmp/tsdb|web\.listen-address=:\d+)$")
    BACKUPS_VOL = {"driver": "local", "driver_opts": {"type": "none", "o": "bind", "device": "${BACKUP_HOST_DIR:-${PWD}/backups}"}}
    ES = "/etc/clickhouse-server/"
    VOL_ALLOW = {"clickhouse": ["ch-data:/var/lib/clickhouse", "backups:/backups", "./conf/config.d/docker_related_config.xml:" + ES + "config.d/docker_related_config.xml:ro",
                                "./conf/config.d/10-hardening.xml:" + ES + "config.d/10-hardening.xml:ro", "./conf/users.d/10-users.xml:" + ES + "users.d/10-users.xml:ro", "./bootstrap:/bootstrap:ro"],
                 "bootstrap": ["./bootstrap:/bootstrap:ro", "./migrations:/migrations:ro"], "backup": ["./bootstrap:/bootstrap:ro"],
                 "prometheus": ["./observability/prometheus.yml:/etc/prometheus/prometheus.yml:ro"]}
    TMPFS_ALLOW = {"clickhouse": ["/tmp", "/var/log/clickhouse-server:size=64m,uid=101,gid=101,mode=0750"], "bootstrap": ["/tmp"], "backup": ["/tmp"], "prometheus": ["/tmp"]}
    PORTS_OK = ["127.0.0.1:${CLICKHOUSE_NATIVE_PORT:-}:9440", "127.0.0.1:${CLICKHOUSE_HTTPS_PORT:-}:8443"]
    dsecs = set()
    for nm, d in docs.items():
        for k in d:
            if k not in TOP_KEYS[nm]: fail("HARDENING", "%s: top-level key %r is not allowed (include, extends and friends are refused)" % (nm, k))
        for k, v in (d.get("volumes") or {}).items():
            if not (v == {} or (k == "backups" and v == BACKUPS_VOL)): fail("HARDENING", "%s: top-level volume %s must be {} (or the one documented backups bind)" % (nm, k))
        for k, v in (d.get("secrets") or {}).items():
            dsecs.add(k)
            if v != {"file": "${CLICKHOUSE_SECRETS_DIR:-./secrets}/" + k}: fail("SECRETS", "%s: secret %s must be exactly {file: ${CLICKHOUSE_SECRETS_DIR:-./secrets}/%s}" % (nm, k, k))
    svcs = {}
    ENVPW = re.compile(r"\b\w*(?:PWD|PASSWORD|PASSWD|SECRET|TOKEN)\w*=\S", re.I)
    want_img = "%s:%s@%s" % (il.get("clickhouse.image"), il.get("clickhouse.tag"), il.get("clickhouse.digest"))
    for nm, d in docs.items():
        sv_all = d.get("services")
        if not isinstance(sv_all, dict) or not sv_all:
            if d: fail("HARDENING", "%s: no services mapping" % nm)
            continue
        if set(sv_all) != SERVICES[nm]: fail("HARDENING", "%s: services must be exactly %s, got %s" % (nm, sorted(SERVICES[nm]), sorted(sv_all)))
        for name, sv in sv_all.items():
            if not isinstance(sv, dict): fail("HARDENING", "%s: service %s is not a mapping" % (nm, name)); continue
            svcs[(nm, name)] = sv
            w = "%s service %s" % (nm, name)
            for k in sv:
                if k not in SVC_KEYS: fail("HARDENING", "%s: key %r is not on the allowlist" % (w, k))
            for k in SVC_NEED:
                if sv.get(k) in (None, 0, "0", [], ""): fail("HARDENING", "%s: %s is required" % (w, k))
            img = sv.get("image")
            if nm == "compose.yml":
                if img != want_img: fail("IMAGE-PIN", "%s: image %r differs from image.lock (image:tag@digest)" % (w, img))
            elif img != "%s:%s@%s" % (ol.get("prometheus.image"), ol.get("prometheus.tag"), ol.get("prometheus.digest")):
                fail("IMAGE-PIN", "%s: image %r must equal observability/image.lock exactly" % (w, img))
            if sv.get("cap_drop") != ["ALL"]: fail("HARDENING", "%s: cap_drop must be exactly [ALL]" % w)
            if sv.get("read_only") is not True: fail("HARDENING", "%s: read_only must be true" % w)
            if sv.get("security_opt") != ["no-new-privileges:true"]: fail("HARDENING", "%s: security_opt must be exactly [no-new-privileges:true]" % w)
            if not re.fullmatch(r"[1-9]\d*:[1-9]\d*", str(sv.get("user", "0"))): fail("HARDENING", "%s: user must be a non-root uid:gid (gid non-zero too)" % w)
            if sv.get("restart", "no") != "no": fail("HARDENING", "%s: restart must be \"no\" or absent" % w)
            if not set(sv.get("profiles") or []) <= {"backup"}: fail("HARDENING", "%s: unknown profile" % w)
            if sv.get("network_mode") not in (None, "service:clickhouse") or (sv.get("network_mode") and name not in ("bootstrap", "backup")): fail("HARDENING", "%s: network_mode may only be service:clickhouse on the jobs (never host)" % w)
            if sv.get("ports") not in (None, PORTS_OK) or (sv.get("ports") and name != "clickhouse"): fail("PORTS", "%s: ports must be exactly %s on the server, got %r" % (w, PORTS_OK, sv.get("ports")))
            if sorted(sv.get("tmpfs") or []) != sorted(TMPFS_ALLOW.get(name, [])): fail("HARDENING", "%s: tmpfs must be exactly %s, got %s" % (w, TMPFS_ALLOW.get(name, []), sv.get("tmpfs")))
            vols = sv.get("volumes") or []
            if not all(isinstance(v, str) for v in vols) or sorted(vols) != sorted(VOL_ALLOW.get(name, [])):
                fail("HARDENING", "%s: volumes must be exactly %s, got %s (mount TARGETS are an allowlist per service; long syntax is refused)" % (w, VOL_ALLOW.get(name, []), vols))
            for s_ in sv.get("secrets") or []:
                if s_ not in dsecs: fail("SECRETS", "%s: secret %r is not declared" % (w, s_))
            env = sv.get("environment") or {}
            if not isinstance(env, dict): fail("SECRETS", "%s: environment must be a mapping" % w); env = {}
            for k, v in env.items():
                if k not in ENV_ALLOW: fail("SECRETS", "%s: environment variable %s is not on the allowlist %s" % (w, k, sorted(ENV_ALLOW)))
                elif not re.fullmatch(ENV_ALLOW[k], str(v)): fail("SECRETS", "%s: environment %s=%r is outside its allowed value" % (w, k, v))
            dep = sv.get("depends_on") or {}
            if not isinstance(dep, dict) or any(k != "clickhouse" or v != {"condition": "service_healthy"} for k, v in dep.items()): fail("HARDENING", "%s: depends_on must be {clickhouse: {condition: service_healthy}}" % w)
            hcd = sv.get("healthcheck")
            if hcd is not None and (not isinstance(hcd, dict) or set(hcd) - {"test", "interval", "timeout", "retries", "start_period"} or hcd.get("test") != ["CMD", "sh", "/bootstrap/healthcheck.sh"]): fail("HARDENING", "%s: healthcheck must be the verified-TLS bootstrap/healthcheck.sh" % w)
            if sv.get("entrypoint") is not None and sv["entrypoint"] not in ENTRYPOINTS: fail("HARDENING", "%s: entrypoint %r is not one of the module's own" % (w, sv["entrypoint"]))
            if sv.get("command") is not None and (name != "prometheus" or not isinstance(sv["command"], list) or not all(isinstance(c, str) and PROM_FLAG.match(c) for c in sv["command"])): fail("HARDENING", "%s: command flags outside the allowlist" % w)
            for s in ystrings({k: v for k, v in sv.items() if k != "environment"}):
                if ENVPW.search(s): fail("SECRETS", "%s: a password in env or argv: %s" % (w, s[:60]))
                for tok in s.split():
                    if re.match(r"^--pass(wor)?d?(=|$)", tok): fail("SECRETS", "%s: password option on argv: %s" % (w, tok[:30]))
    for n_ in ("clickhouse", "bootstrap", "backup"):
        if ("compose.yml", n_) not in svcs: fail("HARDENING", "compose.yml: service %s is missing" % n_)
    if (svcs.get(("compose.yml", "clickhouse")) or {}).get("healthcheck") is None: fail("HARDENING", "the server needs the verified-TLS healthcheck")
    hs = rd(M + "/bootstrap/healthcheck.sh"); hs_code = re.sub(r"(?m)^\s*#.*$", "", hs)
    for tok in ("SELECT 1", "verificationMode>strict", "<secure>true", "9440", "RejectCertificateHandler"):
        if tok not in hs_code: fail("HARDENING", "healthcheck.sh must run SELECT 1 over verified TLS on 9440 (%s missing; comments do not count)" % tok)

    # ---------- CONF: XML is PARSED; every element is on an allowlist; settings.table is the one table of values ----------
    ST = M + "/conf/settings.table"; st_t = rd(ST)
    if hashlib.sha256(st_t.encode()).hexdigest() != "a73dbbdfe7b3f0ec240582221b7a42c302490eea5dc49babe7f8a0c6fc3334ff": fail("CONF", "conf/settings.table differs from the pinned checksum: update the check and the live script together")
    table = []
    for l in st_t.splitlines():
        if l.strip() and not l.startswith("#"):
            p = l.split("\t")
            if len(p) != 3: fail("CONF", "settings.table: bad row %r" % l)
            else: table.append(tuple(p))
    def load_xml(rel):
        try: return ET.fromstring(rd(M + "/conf/" + rel))
        except ET.ParseError as e: fail("CONF", "%s is not well-formed XML: %s" % (rel, e)); return None
    CONF_FILES = {"config.d/docker_related_config.xml": {"/listen_host": "0.0.0.0", "/listen_try": "0"},
                  "config.d/10-hardening.xml": {
                      "/https_port": "8443", "/tcp_port_secure": "9440", "/allow_no_password": "0", "/allow_plaintext_password": "0", "/allow_implicit_no_password": "0",
                      "/openSSL/server/certificateFile": "/run/secrets/ch_server_cert", "/openSSL/server/privateKeyFile": "/run/secrets/ch_server_key", "/openSSL/server/caConfig": "/run/secrets/ch_ca",
                      "/openSSL/server/verificationMode": "none", "/openSSL/server/loadDefaultCAFile": "false", "/openSSL/server/cacheSessions": "true",
                      "/openSSL/server/disableProtocols": "sslv2,sslv3,tlsv1,tlsv1_1", "/openSSL/server/preferServerCiphers": "true",
                      "/include_from": "/run/secrets/ch_admin_hash", "/logger/level": "information", "/logger/console": "1", "/timezone": "UTC",
                      "/max_connections": "512", "/max_concurrent_queries": "64", "/max_server_memory_usage_to_ram_ratio": "0.8",
                      "/prometheus/endpoint": "/metrics", "/prometheus/port": "9363", "/prometheus/metrics": "true", "/prometheus/events": "true", "/prometheus/asynchronous_metrics": "true", "/prometheus/errors": "true",
                      "/storage_configuration/disks/backups/type": "local", "/storage_configuration/disks/backups/path": "/backups/",
                      "/backups/allowed_disk": "backups", "/backups/allowed_path": "/backups/",
                      "/merge_tree/parts_to_delay_insert": "150", "/merge_tree/parts_to_throw_insert": "300",
                      "/query_log/database": "system", "/query_log/table": "query_log", "/query_log/ttl": "event_date + INTERVAL 30 DAY DELETE", "/query_log/flush_interval_milliseconds": "7500",
                      "/part_log/database": "system", "/part_log/table": "part_log", "/part_log/ttl": "event_date + INTERVAL 30 DAY DELETE", "/part_log/flush_interval_milliseconds": "7500",
                      "/http_handlers/rule/url": "/metrics/backup", "/http_handlers/rule/methods": "GET", "/http_handlers/rule/handler/type": "predefined_query_handler",
                      "/http_handlers/rule/handler/content_type": "text/plain; version=0.0.4", "/http_handlers/rule/handler/query": None, "/http_handlers/defaults": ""},
                  "users.d/10-users.xml": {
                      "/include_from": "/run/secrets/ch_admin_hash", "/users/ch_admin/networks/ip": "127.0.0.1", "/users/ch_admin/profile": "admin_p", "/users/ch_admin/quota": "default",
                      "/users/ch_admin/access_management": "1", "/users/ch_admin/password_sha256_hex": "",
                      "/profiles/default/max_memory_usage": "1073741824", "/profiles/default/max_execution_time": "60", "/profiles/default/readonly": "1", "/profiles/default/allow_ddl": "0",
                      "/profiles/admin_p/max_memory_usage": "1073741824", "/profiles/admin_p/max_execution_time": "600", "/profiles/admin_p/readonly": "0", "/profiles/admin_p/allow_ddl": "1",
                      "/quotas/default/interval/duration": "3600", "/quotas/default/interval/queries": "0", "/quotas/default/interval/errors": "0", "/quotas/default/interval/result_rows": "0",
                      "/quotas/default/interval/read_rows": "0", "/quotas/default/interval/execution_time": "0", "/users/default": ""}}
    REMOVABLE = {"/http_port", "/tcp_port", "/mysql_port", "/postgresql_port", "/interserver_http_port", "/users/default"}
    xml_val = {}   # (file-less) path -> text, for the settings.table cross-check
    for rel, allow in CONF_FILES.items():
        root = load_xml(rel)
        if root is None: continue
        if root.tag != "clickhouse": fail("CONF", "%s: root element must be <clickhouse>" % rel)
        seen = {}
        def walk(e, path):
            for c in e:
                p = path + "/" + c.tag
                kids = list(c)
                if p in seen and p not in ("/listen_host", "/users/ch_admin/networks/ip", "/http_handlers/rule"): fail("CONF", "%s: duplicate element %s (the server takes the LAST)" % (rel, p))
                seen[p] = c
                attrs = dict(c.attrib)
                if attrs:
                    if p in REMOVABLE and attrs == {"remove": "1"}: pass
                    elif p == "/users/ch_admin/password_sha256_hex" and attrs == {"incl": "ch_admin_hash"}: pass
                    else: fail("CONF", "%s: element %s has attributes %s that are not on the allowlist" % (rel, p, attrs))
                if p in REMOVABLE:
                    if attrs != {"remove": "1"} or kids or (c.text or "").strip(): fail("CONF", "%s: %s must be exactly <%s remove=\"1\"/>" % (rel, p, c.tag))
                    xml_val[p] = "REMOVED"; continue
                if kids: walk(c, p); continue
                if p not in allow: fail("CONF", "%s: element %s is not on the allowlist" % (rel, p)); continue
                txt = (c.text or "").strip(); xml_val[p] = txt
                if allow[p] is not None and txt != allow[p]: fail("CONF", "%s: %s is %r, must be %r" % (rel, p, txt, allow[p]))
        walk(root, "")
        for p in allow:
            if p not in seen and not (rel.startswith("users") and p == "/users/default") and p not in REMOVABLE: fail("CONF", "%s: required element %s is missing" % (rel, p))
        for p in REMOVABLE:
            if rel.startswith("config.d/10") and p != "/users/default" and p not in seen: fail("CONF", "%s: %s must be removed (<%s remove=\"1\"/>)" % (rel, p, p[1:]))
        if rel.startswith("users") and "/users/default" not in seen: fail("CONF", "%s: the stock default account must be removed" % rel)
        users = [c.tag for c in (list(root.find("users")) if root.find("users") is not None else [])]
        if rel.startswith("users") and sorted(users) != ["ch_admin", "default"]: fail("CONF", "%s: the only accounts defined in XML are ch_admin (and the removed default), got %s" % (rel, users))
    lx_ = load_xml("config.d/10-hardening.xml")
    hq = (lx_ if lx_ is not None else ET.Element("x")).find("http_handlers/rule/handler/query")
    if hq is not None and not re.fullmatch(r"SELECT arrayJoin\(\[concat\([^;]*\)\]\) FROM system\.backups", (hq.text or "").strip()): fail("CONF", "the /metrics/backup handler query must be one fixed SELECT FROM system.backups")
    for p_ in ("/http_port", "/tcp_port", "/mysql_port", "/postgresql_port", "/interserver_http_port"):
        if xml_val.get(p_) != "REMOVED": fail("CONF", "plaintext port element %s must be removed" % p_[1:])
    for kind, name, val in table:
        if kind == "server" and xml_val.get("/" + name) != val: fail("CONF", "settings.table: server %s = %s but the config says %r" % (name, val, xml_val.get("/" + name)))
        elif kind == "port-open" and xml_val.get("/" + name) != val: fail("CONF", "settings.table: port %s must be open on %s, config says %r" % (name, val, xml_val.get("/" + name)))
        elif kind == "port-closed" and xml_val.get("/" + name) != "REMOVED": fail("CONF", "settings.table: port %s must be removed from the config" % name)
        elif kind == "flag" and xml_val.get("/" + name) != val: fail("CONF", "settings.table: %s must be %s in the config" % (name, val))
        elif kind == "mergetree" and xml_val.get("/merge_tree/" + name) != val: fail("CONF", "settings.table: merge_tree %s must be %s" % (name, val))
        elif kind not in ("server", "port-open", "port-closed", "flag", "mergetree", "profile", "quota", "schema"): fail("CONF", "settings.table: unknown kind %s" % kind)

    # ---------- TLS: run the ONE client-config writer hermetically and parse what it wrote ----------
    lib_sh = M + "/bootstrap/lib.sh"; DUMMY = "a&b'c<d>e\\f$g h\"i"
    if ONLY in ("", "TLS"):
        with tempfile.TemporaryDirectory() as td:
            open(td + "/pw", "w").write(DUMMY)
            r = subprocess.run(["bash", "-c", '. "$1" && mk_cnf "$2" someone "$3" tcp && mk_cnf "$2.x" someone "$3" socket', "x", lib_sh, td + "/out", td + "/pw"], capture_output=True, text=True)
            if os.path.isfile(td + "/out.x") or r.returncode == 0: fail("TLS", "mk_cnf must refuse every mode but tcp (an unverified or plaintext login)")
            try:
                c = ET.parse(td + "/out").getroot()
                g = lambda p_: (c.findtext(p_) or "").strip()
                if g("user") != "someone" or g("password") != DUMMY: fail("TLS", "mk_cnf wrote a wrong user/password (escaping)")
                if g("secure") != "true" or g("port") != "9440" or g("host") != "localhost": fail("TLS", "mk_cnf must write secure=true, port 9440, host localhost")
                if g("openSSL/client/verificationMode") != "strict" or g("openSSL/client/caConfig") != "/run/secrets/ch_ca" or g("openSSL/client/loadDefaultCAFile") != "false": fail("TLS", "mk_cnf must verify the server strictly against /run/secrets/ch_ca")
                if g("openSSL/client/invalidCertificateHandler/name") != "RejectCertificateHandler": fail("TLS", "mk_cnf must reject an invalid certificate")
                if stat.S_IMODE(os.stat(td + "/out").st_mode) & 0o077: fail("TLS", "mk_cnf output must be mode 0600")
                if {t.tag for t in c.iter()} - {"config", "user", "password", "host", "port", "secure", "connect_timeout", "openSSL", "client", "caConfig", "verificationMode", "loadDefaultCAFile", "invalidCertificateHandler", "name"}: fail("TLS", "mk_cnf writes an element outside its allowlist")
            except Exception as e: fail("TLS", "mk_cnf output is not parseable: %s" % e)
        for dp, dn, fn in os.walk(M):
            for f in fn:
                if not f.endswith(".sh"): continue
                code = re.sub(r"(?m)^\s*#.*$", "", rd(os.path.join(dp, f)))
                for ln in code.replace("\\\n", " ").splitlines():
                    if "clickhouse-client" in ln and not re.search(r'--config-file|^\s*#|clickhouse-client --version', ln) and not ln.lstrip().startswith(("exec ", "#")) and "docker" not in ln: fail("TLS", "%s: clickhouse-client without --config-file (only mk_cnf may carry login and TLS): %s" % (f, ln.strip()[:60]))
                    if re.search(r"--(secure|accept-invalid-certificate|port[ =]9000|password)\b|--host[ =]\S+ +--port[ =]9000", ln) and f != "healthcheck.sh": fail("TLS", "%s: client TLS/login options belong in mk_cnf: %s" % (f, ln.strip()[:60]))
        ki = rd(M + "/bootstrap/tls-init.sh")
        days_ = [int(x) for x in re.findall(r"-days\s+(\d+)", ki)]
        if "chmod 0400" not in ki or "umask 077" not in ki or not days_ or max(days_) > 30: fail("TLS", "tls-init.sh must write 0400 files with umask 077 and a short-lived (30 day) CA")

    # ---------- SECRETS (files) ----------
    SECRET_RE = [(re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"), "a private key"), (re.compile(r"://[A-Za-z0-9_.-]+:[^@\s$<{}]{3,}@"), "a credentialed URL"),
                 (re.compile(r"(?i)<password>\s*[^<\s%$]"), "a literal <password>"), (re.compile(r"(?i)\bpassword_sha256_hex>\s*[0-9a-f]{16,}"), "a literal password hash"),
                 (re.compile(r"(?im)^\s*(?:export\s+)?\w*(?:password|passwd|secret|token)\w*\s*=\s*[\"']?[A-Za-z0-9+/_-]{8,}[\"']?\s*$"), "a password assignment")]
    for dp, dn, fn in os.walk(M):
        for f in fn:
            fp = os.path.join(dp, f); rel = fp[len(M) + 1:]
            if f.endswith(".example"):
                if stat.S_IMODE(os.stat(fp).st_mode) & 0o077: fail("SECRETS", "%s must be mode 0600 or tighter" % rel)
                if not rd(fp).startswith("change-me"): fail("SECRETS", "%s must be a change-me placeholder" % rel)
                continue
            if re.search(r"secrets/ch_", rel) and not rel.endswith((".md", ".gitignore")): continue
            if not f.endswith((".sh", ".sql", ".xml", ".yml", ".md", ".py", ".table", ".json", ".txt", ".lock", ".gitignore", "Makefile")): continue
            t_ = rd(fp)
            for rx, what in SECRET_RE:
                if rx.search(t_): fail("SECRETS", "%s carries %s" % (rel, what))
    if "chmod" in rd(M + "/bootstrap/lib.sh") and re.search(r"chmod\s+\S*[4-7][0-7]{2}\b", rd(M + "/bootstrap/lib.sh")): fail("SECRETS", "lib.sh must not chmod anything world-readable")

    # ---------- ROLE: tokenise bootstrap/10-roles.sql; EVERY statement shape and every grant is on an allowlist ----------
    APP = {"app.*"}
    ROLE_GRANTS = {
        "r_migrator": {"app.*": {"CREATE TABLE", "CREATE VIEW", "ALTER ADD COLUMN", "ALTER ADD INDEX", "ALTER MATERIALIZE INDEX", "ALTER ADD PROJECTION", "ALTER MATERIALIZE PROJECTION", "ALTER COMMENT COLUMN", "SELECT", "INSERT"}},
        "r_ledger": {"app_meta.schema_migrations": {"SELECT", "INSERT"}, "app_meta.migration_lock": {"CREATE TABLE", "DROP TABLE", "SHOW TABLES"}, "system.tables": {"SELECT"}},
        "r_app_rw": {"app.*": {"SELECT", "INSERT"}}, "r_app_ro": {"app.*": {"SELECT"}},
        "r_monitor": {"system." + t: {"SELECT"} for t in "metrics events asynchronous_metrics parts merges mutations disks errors backups replicas".split()},
        "r_backup": {"app.*": {"BACKUP"}, "disk": {"WRITE"}}}
    USER_ROLE = {"app_migrator": "r_migrator", "app_ledger": "r_ledger", "app_rw": "r_app_rw", "app_ro": "r_app_ro", "monitor": "r_monitor", "backup": "r_backup"}
    USER_PROFILE = {"app_migrator": "migrator_p", "app_ledger": "ledger_p", "app_rw": "app_rw_p", "app_ro": "app_ro_p", "monitor": "monitor_p", "backup": "backup_p"}
    USER_PW = {"app_migrator": "MIGRATOR", "app_ledger": "LEDGER", "app_rw": "APP_RW", "app_ro": "APP_RO", "monitor": "MONITOR", "backup": "BACKUP"}
    def words(st): return [U(t) for t in st]
    def split_commas(st):
        out, cur = [], []
        for t in st:
            if t == ("p", ","): out.append(cur); cur = []
            else: cur.append(t)
        if cur: out.append(cur)
        return out
    rsql = rd(M + "/bootstrap/10-roles.sql"); grants = {}; roles_made = set(); users_made = {}; userrole = {}; profiles = {}; quotas = {}
    for st in sql_stmts(rsql, "10-roles.sql"):
        W = words(st); line = " ".join(W)
        if re.fullmatch(r"CREATE ROLE OR REPLACE \w+", line): roles_made.add(unq(st[4]))
        elif W[0] == "GRANT" and "ON" in W and len(W) > 4 and W[-2] == "TO":
            i = W.index("ON"); role = unq(st[-1])
            if "OPTION" in W or "ALL" in W[:i] or "PRIVILEGES" in W[:i]: fail("ROLE", "no GRANT OPTION and no ALL: %s" % line[:80]); continue
            tgt = "".join((unq(t) if t[0] in "bs" else t[1]) for t in st[i + 1:-2]).lower()
            if tgt in ("*.*", "*"): fail("ROLE", "global grant to %s: %s" % (role, line[:80]))
            privs = {" ".join(U(t) for t in p) for p in split_commas(st[1:i])}
            grants.setdefault(role, {}).setdefault(tgt, set()).update(privs)
        elif re.fullmatch(r"GRANT \w+ TO \w+", line): userrole[unq(st[3])] = unq(st[1])
        elif W[:4] == ["CREATE", "USER", "OR", "REPLACE"]:
            m = re.fullmatch(r"CREATE USER OR REPLACE (\w+) IDENTIFIED WITH SHA256_HASH BY \{ PW_(\w+) : STRING \} HOST ANY", line)
            u = unq(st[4]) if len(st) > 4 else "?"
            if not m or USER_PW.get(u) != m.group(2): fail("ROLE", "account statement outside the allowlist (sha256_hash from its own {pw_x:String} parameter, HOST ANY only): %s" % line[:90])
            users_made[u] = 1
        elif W[:6] == ["CREATE", "SETTINGS", "PROFILE", "OR", "REPLACE"] + W[5:6] and len(W) > 8 and W[6] == "SETTINGS" and W[-2] == "TO":
            sd = {}
            for el in split_commas(st[7:-2]):
                ws = [U(t) if t[0] == "w" else t[1] for t in el]
                if len(ws) < 3 or ws[1] != "=": fail("ROLE", "bad profile element: %s" % " ".join(ws)); continue
                v_, k_, mn, mx, wr = el[2][1], 3, None, None, None
                while k_ < len(ws):
                    if ws[k_] == "MIN" and k_ + 1 < len(ws): mn = ws[k_ + 1]; k_ += 2
                    elif ws[k_] == "MAX" and k_ + 1 < len(ws): mx = ws[k_ + 1]; k_ += 2
                    elif ws[k_] in ("CONST", "READONLY") and wr is None: wr = "const"; k_ += 1
                    elif ws[k_] in ("WRITABLE", "CHANGEABLE_IN_READONLY") and wr is None: wr = ws[k_].lower(); k_ += 1
                    else: fail("ROLE", "profile element %s: unexpected %s (MIN/MAX/CONST/WRITABLE/CHANGEABLE_IN_READONLY only)" % (el[0][1], ws[k_])); break
                sd[el[0][1]] = v_ + (";min=" + mn if mn else "") + (";max=" + mx if mx else "") + (";" + wr if wr else "")
            profiles[unq(st[5])] = (unq(st[-1]), sd)
        elif len(W) > 9 and W[:5] == ["CREATE", "QUOTA", "OR", "REPLACE", W[4]] and W[5:7] == ["FOR", "INTERVAL"] and W[-2] == "TO" and W[9] == "MAX":
            qs_ = split_commas(st[10:-2]); qv = {}
            for el in qs_:
                if len(el) != 3 or el[1] != ("p", "="): fail("ROLE", "bad quota element in %s" % unq(st[4])); continue
                qv[el[0][1]] = el[2][1]
            unit_ = {"SECOND": 1, "MINUTE": 60, "HOUR": 3600, "DAY": 86400}.get(W[8], 0)
            quotas[unq(st[4])] = (unq(st[-1]), ";".join([str(int(W[7]) * unit_ if W[7].isdigit() else 0)] + ["%s=%s" % (k_, qv[k_]) for k_ in sorted(qv)] + ["to=" + unq(st[-1])]))
        else: fail("ROLE", "10-roles.sql: statement shape is not on the allowlist: %s" % line[:90])
    if roles_made != set(ROLE_GRANTS): fail("ROLE", "roles must be exactly %s, got %s" % (sorted(ROLE_GRANTS), sorted(roles_made)))
    for role in ROLE_GRANTS:
        if grants.get(role) != ROLE_GRANTS[role]: fail("ROLE", "%s grants must be exactly %s, got %s" % (role, {k: sorted(v) for k, v in ROLE_GRANTS[role].items()}, {k: sorted(v) for k, v in (grants.get(role) or {}).items()}))
    for role in grants:
        if role not in ROLE_GRANTS: fail("ROLE", "grant to unknown role %s" % role)
    if set(users_made) != set(USER_ROLE): fail("ROLE", "accounts must be exactly %s, got %s" % (sorted(USER_ROLE), sorted(users_made)))
    if userrole != USER_ROLE: fail("ROLE", "each account gets exactly its own role: %s" % USER_ROLE)
    for u_, p_ in USER_PROFILE.items():
        if profiles.get(p_, (None,))[0] != u_: fail("ROLE", "profile %s must apply TO %s only" % (p_, u_))
    if set(profiles) != set(USER_PROFILE.values()): fail("ROLE", "profiles must be exactly %s" % sorted(USER_PROFILE.values()))
    qwant = {n: v for k, n, v in table if k == "quota"}
    if {k: v[1] for k, v in quotas.items()} != qwant: fail("ROLE", "quotas must equal settings.table exactly (a quota may not be missing, extra or changed): files %s, table %s" % ({k: v[1] for k, v in quotas.items()}, qwant))
    prof_sql = {k_: v_[1] for k_, v_ in profiles.items()}
    xd = load_xml("users.d/10-users.xml")
    for pn in ("default", "admin_p"):
        prof_sql[pn] = {c.tag: (c.text or "").strip() for c in (list(xd.find("profiles/" + pn)) if xd is not None and xd.find("profiles/" + pn) is not None else [])}
    pwant = {}
    for kind, name, val in table:
        if kind == "profile": pn_, sn_ = name.split(".", 1); pwant.setdefault(pn_, {})[sn_] = val
    if set(pwant) != set(prof_sql): fail("ROLE", "profiles must be exactly %s (the table's), got %s" % (sorted(pwant), sorted(prof_sql)))
    for pn_ in sorted(set(pwant) & set(prof_sql)):
        if prof_sql[pn_] != pwant[pn_]: fail("ROLE", "profile %s must hold exactly the settings and constraints of settings.table: files %s, table %s" % (pn_, prof_sql[pn_], pwant[pn_]))
    # privilege SQL anywhere else is a finding: only 10-roles.sql (and the DDL of the ledger) may carry it
    for dp, dn, fn in os.walk(M):
        for f in fn:
            if f.endswith(".sh"):
                code = re.sub(r"(?m)^\s*#.*$", "", rd(os.path.join(dp, f)))
                if re.search(r"(?i)\b(GRANT|REVOKE|CREATE\s+(USER|ROLE|QUOTA)|ALTER\s+USER|IDENTIFIED|SETTINGS\s+PROFILE)\b", code.replace("'$", " ")) and f != "migrate.sh": fail("ROLE", "%s: privilege SQL belongs in bootstrap/10-roles.sql" % f)
    ledger = [" ".join(words(s)) for s in sql_stmts(rd(M + "/bootstrap/ledger.sql"), "ledger.sql")]
    if len(ledger) != 3 or not (ledger[0] == "CREATE DATABASE IF NOT EXISTS APP" and ledger[1] == "CREATE DATABASE IF NOT EXISTS APP_META" and ledger[2].startswith("CREATE TABLE IF NOT EXISTS APP_META . SCHEMA_MIGRATIONS")): fail("ROLE", "ledger.sql must hold exactly the two databases and the ledger table")

    # ---------- TREE: the unit's directory listing is an allowlist ----------
    MODULE_SCRIPTS = ["scripts/clickhouse-check.sh", "scripts/clickhouse-live.sh", "scripts/tests/clickhouse-selftest.sh", "scripts/tests/clickhouse-live-mutants.sh"]
    if MANIFEST and ONLY in ("", "TREE"):
        for dp, dn, fn in os.walk(R + "/scripts"):
            for f in fn:
                rel = os.path.relpath(os.path.join(dp, f), R)
                if rel not in MODULE_SCRIPTS: fail("TREE", "%s is placed by module.json (scripts/**) but is not on the module's script list in this check: add it there so it is scanned" % rel)
    if ONLY in ("", "TREE"):
        TREE = [r"\.gitignore", r"CLIENT\.md", r"Makefile", r"README\.md", r"compose\.yml", r"compose\.observability\.yml", r"image\.lock",
                r"bootstrap/(10-roles\.sql|ledger\.sql|backup\.sh|dc\.sh|healthcheck\.sh|init\.sh|lib\.sh|migrate\.sh|sql\.sh|tls-init\.sh)",
                r"conf/(settings\.table|config\.d/(docker_related_config|10-hardening)\.xml|users\.d/10-users\.xml)", r"gates/plan_check\.py", r"gates/expect/[a-z0-9_]+\.json", r"gates/negative/[a-z0-9_]+\.(sql|json)",
                r"migrations/README\.md", r"migrations/\d{4}_[a-z0-9_]+\.sql", r"observability/(RUNBOOK\.md|image\.lock|required-metrics\.txt|prometheus\.yml)",
                r"observability/alerts/(clickhouse\.rules\.yml|clickhouse\.rules\.test\.yml)", r"queries/[a-z0-9_]+\.sql", r"secrets/(\.gitignore|README\.md)",
                r"secrets/ch_(admin|app_rw|app_ro|migrator|ledger|monitor|backup)_password\.example", r"backups/(\.gitignore|README\.md)"]
        RUNTIME = re.compile(r"secrets/(ch_(admin|app_rw|app_ro|migrator|ledger|monitor|backup)_password|ch_ca|ch_server_cert|ch_server_key|ch_admin_hash)$")
        SUSPECT = re.compile(r"(compose|^\.env|\.xml$|\.ya?ml$|override)", re.I)
        for dp, dn, fn in os.walk(M):
            rel_d = os.path.relpath(dp, M)
            for n in dn:
                if os.path.islink(os.path.join(dp, n)): fail("TREE", "%s is a symlink" % os.path.join(rel_d, n))
            for n in fn:
                rel = os.path.normpath(os.path.join(rel_d, n)); fp = os.path.join(dp, n)
                if os.path.islink(fp): fail("TREE", "%s is a symlink" % rel); continue
                if any(re.fullmatch(t, rel) for t in TREE): continue
                if RUNTIME.match(rel):
                    if stat.S_IMODE(os.stat(fp).st_mode) & 0o077: fail("TREE", "runtime secret %s must be mode 0400/0600" % rel)
                    continue
                fail("TREE", "%s is not an expected file of this unit%s" % (rel, " (compose merges override/.env files and the server reads every XML file of config.d/users.d: nothing unlisted may sit here)" if SUSPECT.search(n) else ""))

    # ---------- COMPOSE wrapper: lib.sh dc is the only `docker compose`; its behaviour is proven here with a fake docker ----------
    def compose_hits(text, skip_dc):
        hits = []; heredoc = None; in_dc = False
        for ln in text.replace("\\\n", " ").splitlines():
            if heredoc is not None:
                if ln.strip() == heredoc: heredoc = None
                continue
            if skip_dc:
                if re.match(r"^dc\(\)\s*\{", ln): in_dc = True
                if in_dc:
                    if ln.startswith("}"): in_dc = False
                    continue
            toks = []
            for t in re.findall(r"""'[^']*'|"(?:[^"\\]|\\.)*"|[^\s'"]+""", ln):
                if t.startswith("#"): break
                toks.append(t)
            masked = re.sub(r"'[^']*'|\"[^\"]*\"", lambda m_: "x" * len(m_.group()), ln)
            for i, t in enumerate(toks):
                bare = t.strip("'\"")
                if t[0] not in "'\"" and "docker-compose" in t: hits.append(ln.strip()[:70])
                elif bare == "compose" and i > 0: hits.append(ln.strip()[:70])
            hm = re.search(r"(?<!<)<<(?!<)-?\s*", masked)
            if hm:
                dm = re.match(r"""['"]?(\w+)['"]?""", ln[hm.end():])
                if dm: heredoc = dm.group(1)
        return hits
    if ONLY in ("", "COMPOSE"):
        files_ = [M + "/Makefile"]
        for dp, dn, fn in os.walk(M):
            files_ += [os.path.join(dp, f) for f in fn if f.endswith(".sh")]
        # scripts/ is shared with other units in an assembled repo: scan the files THIS module ships (the fixed list below); in the module tree
        # (--manifest) scan every scripts/**.sh, and the TREE rule refuses any file that is not on the list, so a new script cannot ship unscanned
        for f_ in MODULE_SCRIPTS: files_.append(R + "/" + f_)
        if MANIFEST:
            for dp, dn, fn in os.walk(R + "/scripts"):
                files_ += [os.path.join(dp, f) for f in fn if f.endswith(".sh")]
        files_ = [f for f in files_ if os.path.isfile(f)]
        for p_ in sorted(set(files_)):
            for h_ in compose_hits(rd(p_), p_.endswith("/bootstrap/lib.sh")): fail("COMPOSE", "%s: `compose` as an argument of a command outside lib.sh dc(): %s" % (p_[len(R)+1:], h_))
    if ONLY in ("", "COMPOSE"):
        with tempfile.TemporaryDirectory() as td:
            os.mkdir(td + "/bin"); fake = td + "/bin/docker"
            open(fake, "w").write("#!/bin/sh\nprintf 'ARG %s\\n' \"$@\"\nenv | grep '^COMPOSE_' | sed 's/^/ENV /' || true\n"); os.chmod(fake, 0o755)
            env = {"PATH": td + "/bin:/usr/bin:/bin", "HOME": td, "COMPOSE_FILE": "evil.yml", "COMPOSE_PROFILES": "evil", "COMPOSE_PROJECT_NAME": "evil", "COMPOSE_ENV_FILES": "/x"}
            for obs in (False, True):
                r = subprocess.run(["bash", "-c", '. "$1" && dc proj %s--profile backup config' % ("--obs " if obs else ""), "x", lib_sh], capture_output=True, text=True, env=env)
                args = [l[4:] for l in r.stdout.splitlines() if l.startswith("ARG ")]
                d = os.path.realpath(M)
                want = ["compose", "--env-file", "/dev/null", "--project-directory", d, "-p", "proj", "-f", d + "/compose.yml"] + (["-f", d + "/compose.observability.yml"] if obs else []) + ["--profile", "backup", "config"]
                if [os.path.realpath(a) if a.startswith("/") and a != "/dev/null" else a for a in args] != want or "ENV " in r.stdout:
                    fail("COMPOSE", "lib.sh dc must run docker compose with explicit -f files, --env-file /dev/null, --project-directory and no COMPOSE_* env (got %s %s)" % (args, [l for l in r.stdout.splitlines() if l.startswith("ENV ")]))

    # ---------- MIGRATION / SCHEMA ----------
    migd = M + "/migrations"; migs = ls(migd, ".sql"); mig_txt = {}
    FORBID = {"GRANT", "REVOKE", "DROP", "TRUNCATE", "DETACH", "ATTACH", "SYSTEM", "KILL", "BEGIN", "COMMIT", "ROLLBACK", "USE", "SET", "DATABASE", "RENAME", "EXCHANGE", "OPTIMIZE"}
    FAMILY = {"MERGETREE", "SUMMINGMERGETREE", "AGGREGATINGMERGETREE", "REPLACINGMERGETREE"}
    MONEY = re.compile(r"(?i)(amount|price|total|cost|balance|fee|revenue)")
    tables, orderby, projections, skip_idx = {}, {}, {}, set()
    ALTER_OK = {("ADD", "COLUMN"), ("ADD", "INDEX"), ("ADD", "PROJECTION"), ("MATERIALIZE", "INDEX"), ("MATERIALIZE", "PROJECTION"), ("COMMENT", "COLUMN")}
    ALTER_DESTRUCTIVE = {("MODIFY", "TTL"), ("MODIFY", "COLUMN"), ("DROP", "PARTITION")}
    ENGINE_SETTINGS = {"ttl_only_drop_parts", "index_granularity"}
    COL_TYPES = {"UINT8", "UINT16", "UINT32", "UINT64", "INT8", "INT16", "INT32", "INT64", "DECIMAL", "STRING", "LOWCARDINALITY", "NULLABLE", "DATETIME", "DATETIME64", "DATE", "DATE32", "FIXEDSTRING", "ENUM8", "ENUM16", "FLOAT32", "FLOAT64", "BOOL", "UUID"}
    SKIP_TYPES = {"BLOOM_FILTER", "MINMAX", "SET", "TOKENBF_V1", "NGRAMBF_V1"}
    ORDER_PREFIX = {"events": ["tenant_id", "event_type", "event_time"], "events_hourly": ["tenant_id", "event_type", "hour"]}
    UNIT_DAYS = {"DAY": 1, "WEEK": 7, "MONTH": 30, "YEAR": 365}
    MIN_TTL = int(next((v for k, n, v in table if k == "schema" and n == "ttl_min_days"), "0"))
    CLAUSES = {"ENGINE", "PARTITION", "ORDER", "PRIMARY", "TTL", "SETTINGS", "COMMENT", "SAMPLE", "AS"}
    def mparen(st, i):
        d = 0
        for k in range(i, len(st)):
            if st[k] == ("p", "("): d += 1
            elif st[k] == ("p", ")"):
                d -= 1
                if d == 0: return k
        return None
    def dsplit(toks):
        out, cur, d = [], [], 0
        for t in toks:
            if t == ("p", "("): d += 1
            elif t == ("p", ")"): d -= 1
            if t == ("p", ",") and d == 0: out.append(cur); cur = []
            else: cur.append(t)
        if cur: out.append(cur)
        return out
    def ids(toks):
        """a comma list of plain identifiers (optionally in one pair of parens); None when anything else is in it"""
        if toks and toks[0] == ("p", "(") and toks[-1] == ("p", ")"): toks = toks[1:-1]
        out = []
        for el in dsplit(toks):
            if len(el) != 1 or el[0][0] not in "wb": return None
            out.append(unq(el[0]).lower())
        return out
    guard_of = {}
    for i, f in enumerate(migs, 1):
        if not re.fullmatch(r"\d{4}_[a-z0-9_]+\.sql", f) or int(f[:4]) != i: fail("MIGRATION", "%s: names must be NNNN_snake_case.sql, contiguous from 0001" % f); continue
        t_ = rd(migd + "/" + f); mig_txt[f] = t_; stt = sql_stmts(t_, f)
        if len(stt) != 1: fail("MIGRATION", "%s: exactly ONE statement per file (DDL is not transactional: a second statement is a half-applied file), found %d" % (f, len(stt))); continue
        st = stt[0]; W = words(st); destr = f.endswith("_destructive.sql")
        bad = FORBID & {w for t, w in zip(st, W) if t[0] == "w"}
        if bad: fail("MIGRATION", "%s: forbidden word(s) %s (no grants, drops, transactions, USE, SET, databases)" % (f, sorted(bad)))
        if re.search(r"/\*!", t_): fail("MIGRATION", "%s: executable comment" % f)
        if re.search(r"(?im)^--\s*(\+migrate down|down\b)", t_): fail("MIGRATION", "%s: forward-only: no down section" % f)
        if any(w in ("APP_META", "SYSTEM", "DEFINER", "SECURITY") for t, w in zip(st, W) if t[0] == "w"): fail("MIGRATION", "%s: a migration may not name app_meta, system, DEFINER or SQL SECURITY" % f)
        # ---- head: CREATE [MATERIALIZED] TABLE|VIEW [IF NOT EXISTS] app.x   |   ALTER TABLE app.x
        j = 0; mv = False
        if W[0] == "CREATE":
            j = 1
            if W[j] == "MATERIALIZED": mv = True; j += 1
            if W[j] != ("VIEW" if mv else "TABLE"): fail("MIGRATION", "%s: only CREATE TABLE and CREATE MATERIALIZED VIEW are allowed (got CREATE %s)" % (f, W[j])); continue
            j += 1
            if W[j:j + 3] == ["IF", "NOT", "EXISTS"]: j += 3
        elif W[0] == "ALTER" and W[1] == "TABLE": j = 2
        else: fail("MIGRATION", "%s: a migration is CREATE TABLE, CREATE MATERIALIZED VIEW or ALTER TABLE, not %s" % (f, " ".join(W[:2]))); continue
        if not (len(st) > j + 2 and st[j + 1] == ("p", ".") and unq(st[j]).lower() == "app"): fail("MIGRATION", "%s: the object must be named app.<name> (no default database, no other database)" % f); continue
        tn = unq(st[j + 2]).lower(); j += 3
        if W[0] == "ALTER":
            acts = dsplit(st[j:]); T0 = tn
            if destr:
                gm = re.search(r"(?m)^--\s*guard:\s*app\.(\w+)\s*$", t_)
                if not gm or gm.group(1) != tn: fail("MIGRATION", "%s: a destructive migration needs a '-- guard: app.%s' line naming its table" % (f, tn))
                else: guard_of[f] = tn
            for a in acts:
                aw = tuple(U(t) for t in a[:2])
                if aw not in (ALTER_DESTRUCTIVE if destr else ALTER_OK):
                    fail("MIGRATION", "%s: ALTER action %s is not on the %sallowlist %s" % (f, " ".join(aw) or "?", "destructive " if destr else "", sorted(" ".join(x) for x in (ALTER_DESTRUCTIVE if destr else ALTER_OK)))); continue
                if aw == ("ADD", "PROJECTION") and "FROM" in [U(t) for t in a]: fail("MIGRATION", "%s: a projection may not have a FROM" % f)
            for nm_ in re.findall(r"ADD\s+INDEX\s+(?:IF\s+NOT\s+EXISTS\s+)?(\w+)", t_, re.I): skip_idx.add((tn, nm_.lower()))
            for nm_ in re.findall(r"ADD\s+PROJECTION\s+(?:IF\s+NOT\s+EXISTS\s+)?(\w+)", t_, re.I): projections.setdefault(tn, {})[nm_.lower()] = 1
            for cm in re.finditer(r"(?i)ADD\s+COLUMN\s+(?:IF\s+NOT\s+EXISTS\s+)?[`\"]?(\w+)[`\"]?\s+(Nullable\()?(Float32|Float64|BFloat16)\b", t_):
                if MONEY.search(cm.group(1)): fail("SCHEMA", "%s: money-like column %s must be Decimal, not %s" % (f, cm.group(1), cm.group(3)))
            continue
        if destr: fail("MIGRATION", "%s: a destructive migration is an ALTER TABLE" % f); continue
        if mv:
            if W[j] != "TO" or not (st[j + 2] == ("p", ".") and unq(st[j + 1]).lower() == "app") or W[j + 4:j + 6] != ["AS", "SELECT"]: fail("SCHEMA", "%s: a materialized view must read TO app.<table> AS SELECT (an implicit .inner table cannot be addressed or backed up on its own)" % f); continue
            tgt = unq(st[j + 3]).lower()
            if tgt not in tables: fail("SCHEMA", "%s: the TO target app.%s is not a table created by an earlier migration" % (f, tgt))
            nfrom = 0
            for k, w in enumerate(W):
                if st[k][0] == "w" and w in ("FROM", "JOIN"):
                    nfrom += 1
                    if not (k + 3 < len(st) and st[k + 2] == ("p", ".") and unq(st[k + 1]).lower() == "app" and st[k + 3] != ("p", "(") and unq(st[k + 3]).lower() in tables): fail("SCHEMA", "%s: a materialized view may only read FROM/JOIN plain app.<table> of this module (no table function, no subquery)" % f)
            if nfrom == 0: fail("SCHEMA", "%s: a materialized view needs a FROM" % f)
            continue
        # ---- CREATE TABLE app.x ( columns ) clauses
        tables[tn] = st
        if st[j] != ("p", "(") or mparen(st, j) is None: fail("SCHEMA", "%s: CREATE TABLE needs an explicit column list (no AS SELECT / AS other_table)" % f); continue
        e_ = mparen(st, j); cols = {}
        for el in dsplit(st[j + 1:e_]):
            ew = [U(t) for t in el]
            if ew[0] == "PROJECTION":
                if "FROM" in ew or ew[2:5] != ["(", "SELECT", "*"] and ew[2:3] != ["("]: fail("SCHEMA", "%s: projection %s must be (SELECT ... ORDER BY ...) without FROM" % (f, el[1][1]))
                projections.setdefault(tn, {})[unq(el[1]).lower()] = 1
            elif ew[0] == "INDEX":
                if len(el) < 6 or "TYPE" not in ew or ew[ew.index("TYPE") + 1] not in SKIP_TYPES or "GRANULARITY" not in ew: fail("SCHEMA", "%s: skip index %s must be INDEX name expr TYPE {%s} GRANULARITY n" % (f, el[1][1], "|".join(sorted(SKIP_TYPES)))); continue
                skip_idx.add((tn, unq(el[1]).lower()))
            else:
                if len(el) < 2 or ew[1] not in COL_TYPES: fail("SCHEMA", "%s: column %s has a type outside the allowlist" % (f, el[0][1] if el else "?")); continue
                cols[unq(el[0]).lower()] = ew[1]
                if MONEY.search(el[0][1]) and ew[1] in ("FLOAT32", "FLOAT64", "BFLOAT16") or MONEY.search(el[0][1]) and ew[1] == "NULLABLE" and ew[3:4] and ew[3] in ("FLOAT32", "FLOAT64"): fail("SCHEMA", "%s: money-like column %s must be Decimal, not %s" % (f, el[0][1], el[1][1]))
        rest = st[e_ + 1:]; seg = {}; cur = None; d = 0
        for t in rest:
            if t == ("p", "("): d += 1
            elif t == ("p", ")"): d -= 1
            if d == 0 and t[0] == "w" and U(t) in CLAUSES and (cur is None or U(t) not in ("BY", "KEY")) and not (U(t) == "ORDER" and False):
                cur = U(t); seg[cur] = []; continue
            if cur is None: fail("SCHEMA", "%s: unexpected tokens after the column list" % f); break
            seg[cur].append(t)
        for bad_ in ("AS", "SAMPLE"):
            if bad_ in seg: fail("SCHEMA", "%s: %s is not allowed (no CREATE TABLE ... AS, no sampling key)" % (f, bad_))
        eg = seg.get("ENGINE")
        if not eg or len(eg) != 2 or eg[0] != ("p", "=") or U(eg[1]) not in FAMILY: fail("SCHEMA", "%s: ENGINE must be one of %s (no parameters)" % (f, sorted(FAMILY)))
        dcols = {c for c, ty in cols.items() if ty.startswith("DATE")}
        pb = seg.get("PARTITION")
        if pb is not None:
            pj = "".join(U(t) if t[0] == "w" else t[1] for t in pb[1:]); pm = re.fullmatch(r"TOYYYYMM\((\w+)\)", pj)
            if not pm or pm.group(1).lower() not in dcols: fail("SCHEMA", "%s: PARTITION BY must be exactly toYYYYMM(<a Date/DateTime column of this table>) (a few dozen partitions at most), got %s" % (f, pj))
        else: fail("SCHEMA", "%s: a MergeTree table needs PARTITION BY toYYYYMM(<time column>)" % f)
        ob = ids(seg["ORDER"][1:]) if "ORDER" in seg else None
        if not ob: fail("SCHEMA", "%s: ORDER BY must be a non-empty list of plain columns (tuple() disables the primary index)" % f)
        else:
            orderby[tn] = ob
            if any(c not in cols for c in ob): fail("SCHEMA", "%s: ORDER BY names a column the table does not have" % f)
            if tn not in ORDER_PREFIX or ob[:len(ORDER_PREFIX[tn])] != ORDER_PREFIX[tn]: fail("SCHEMA", "%s: ORDER BY leading columns must match the declared expectation %s" % (f, ORDER_PREFIX.get(tn, "(none declared for this table: add it to ORDER_PREFIX)")))
            if "PRIMARY" in seg:
                pk = ids(seg["PRIMARY"][1:])
                if not pk or ob[:len(pk)] != pk: fail("SCHEMA", "%s: PRIMARY KEY must be absent or a non-empty prefix of ORDER BY" % f)
        tg = seg.get("TTL")
        if not tg: fail("SCHEMA", "%s: a MergeTree table needs a TTL ... DELETE (no TTL = unbounded growth)" % f)
        else:
            tj = "".join(U(t) if t[0] == "w" else t[1] for t in tg); tm = re.fullmatch(r"(\w+)\+INTERVAL(\d+)(DAY|WEEK|MONTH|YEAR)DELETE", tj)
            if not tm or tm.group(1).lower() not in dcols: fail("SCHEMA", "%s: TTL must be <time column> + INTERVAL n DAY|WEEK|MONTH|YEAR DELETE (no TO DISK/VOLUME, no seconds), got %s" % (f, tj))
            elif int(tm.group(2)) * UNIT_DAYS[tm.group(3)] < MIN_TTL: fail("SCHEMA", "%s: TTL %s is shorter than the minimum retention of %d days in settings.table" % (f, tj, MIN_TTL))
        sg = seg.get("SETTINGS", [])
        for el in dsplit(sg):
            if len(el) != 3 or el[1] != ("p", "=") or el[0][1].lower() not in ENGINE_SETTINGS or el[2][0] != "w" or not el[2][1].isdigit(): fail("SCHEMA", "%s: table SETTINGS may only set %s to a number (no disk, storage_policy or other setting)" % (f, sorted(ENGINE_SETTINGS)))
        for cl in seg:
            if cl not in ("ENGINE", "PARTITION", "ORDER", "PRIMARY", "TTL", "SETTINGS", "COMMENT", "AS", "SAMPLE"): fail("SCHEMA", "%s: clause %s is not allowed" % (f, cl))
    if not migs: fail("MIGRATION", "no migrations")
    if not any(re.search(r"(?i)^\s*PROJECTION\b|ADD\s+PROJECTION", t_, re.M) for t_ in mig_txt.values()): fail("SCHEMA", "the module must keep one projection (the by_user path)")
    if not any(re.search(r"(?i)\bINDEX\s+\w+\s+\w+\s+TYPE\s+bloom_filter", t_) for t_ in mig_txt.values()): fail("SCHEMA", "the module must keep one skip index (bloom_filter)")
    if not any("MATERIALIZED" in t_.upper() and re.search(r"(?i)\bTO\s+app\.", t_) for t_ in mig_txt.values()) or not any("SUMMINGMERGETREE" in t_.upper() or "AGGREGATINGMERGETREE" in t_.upper() for t_ in mig_txt.values()): fail("SCHEMA", "the module must keep a materialized view feeding a Summing/AggregatingMergeTree rollup")
    mg = rd(M + "/bootstrap/migrate.sh"); mg_code = re.sub(r"(?m)^\s*#.*$", "", mg)
    for tok in ("GRANT|REVOKE|DROP|TRUNCATE", "migration_lock", "DIRTY", "exit 75", "sha256sum", "checksum", "(CREATE|ALTER)", "DATABASE", "</dev/null", "toUInt8(state)", "app_ledger", "app_migrator", "statements: ", "refused by default", "MIGRATE_EXPECT_ROWS", "guard: ", "MIGRATE_ALLOW_DESTRUCTIVE", "outside the allowlist"):
        if tok not in mg_code: fail("MIGRATION", "migrate.sh must keep %r (a refusal, the lock, the dirty state or the ledger split)" % tok)
    if not re.search(r"not transactional", rd(migd + "/README.md"), re.I) or "ONE statement" not in rd(migd + "/README.md").replace("one statement", "ONE statement"): fail("MIGRATION", "migrations/README.md must state DDL is not transactional and one statement per file")
    if "not transactional" not in mg.lower() and "NOT TRANSACTIONAL" not in mg: fail("MIGRATION", "migrate.sh must state that DDL is not transactional and what a half-failed migration leaves")

    # ---------- EXPLAIN: every query has an expectation naming an index or projection that exists ----------
    qd, ed, nd = M + "/queries", M + "/gates/expect", M + "/gates/negative"
    qs = {f[:-4] for f in ls(qd, ".sql")}; es = {f[:-5] for f in ls(ed, ".json")}
    if qs != es: fail("EXPLAIN", "queries and expectations differ: %s" % sorted(qs ^ es))
    if not qs: fail("EXPLAIN", "no hot queries")
    for q in sorted(qs & es):
        try: e = json.loads(rd(ed + "/" + q + ".json"))
        except Exception as x: fail("EXPLAIN", "%s.json unreadable: %s" % (q, x)); continue
        qt = rd(qd + "/" + q + ".sql"); need = set(re.findall(r"\{(\w+):\w+\}", qt))
        if e.get("query") != q or set(e.get("params", {})) != need: fail("EXPLAIN", "%s: expectation must name the query and give every parameter %s" % (q, sorted(need)))
        if not re.search(r"(?i)\bWHERE\b", qt) or not re.search(r"(?i)\bLIMIT\b|\bGROUP BY\b|\bWHERE\b", qt): fail("EXPLAIN", "%s: a hot query needs a WHERE" % q)
        for rd_ in e.get("reads") or [{}]:
            tb = (rd_.get("table") or "").replace("app.", "", 1)
            if tb not in tables: fail("EXPLAIN", "%s: table %r is not created by a migration" % (q, rd_.get("table"))); continue
            if not 0 < rd_.get("max_selected_ratio", 0) <= 0.75: fail("EXPLAIN", "%s: max_selected_ratio must be in (0, 0.75]" % q)
            if rd_.get("index") == "Skip":
                if (tb, str(rd_.get("name")).lower()) not in skip_idx: fail("EXPLAIN", "%s: skip index %r does not exist on %s" % (q, rd_.get("name"), tb))
            elif rd_.get("index") == "PrimaryKey":
                if rd_.get("node") != rd_.get("table"):
                    if str(rd_.get("node")).lower() not in projections.get(tb, {}) or rd_.get("projection") != rd_.get("node"): fail("EXPLAIN", "%s: projection %r does not exist on %s" % (q, rd_.get("node"), tb))
                elif rd_.get("keys") and orderby.get(tb, [])[:len(rd_["keys"])] != [k.lower() for k in rd_["keys"]]: fail("EXPLAIN", "%s: keys %s are not a prefix of %s's ORDER BY %s" % (q, rd_["keys"], tb, orderby.get(tb)))
            else: fail("EXPLAIN", "%s: index must be PrimaryKey or Skip" % q)
    pc = rd(M + "/gates/plan_check.py")
    for tok in ("EXPLAIN json = 1, indexes = 1", "MIN_GRANULES", "max_selected_ratio", "must_fail", "Initial Granules", "can differ", "not named by the expectation"):
        if tok not in pc: fail("EXPLAIN", "plan_check.py must keep %r" % tok)
    for f in ls(nd, ".json"):
        if not os.path.isfile(nd + "/" + f[:-5] + ".sql"): fail("EXPLAIN", "negative case %s has no .sql" % f)
    if not ls(nd, ".json"): fail("EXPLAIN", "the gate needs a negative case it must flag")
    lv = rd(R + "/scripts/clickhouse-live.sh")
    if (ONLY in ("", "LIVE")) and os.path.isfile(R + "/scripts/clickhouse-live.sh"):
        for tok in ("conf/settings.table", "system.server_settings", "system.merge_tree_settings", "system.settings_profile_elements", "system.grants", "system.users", "plan_check.py", "RESTORE DATABASE", "sipHash64", "required-metrics.txt", "migration_lock", "bootstrap/dc.sh", "trap"):
            if tok not in lv: fail("LIVE", "clickhouse-live.sh must read back / run %s" % tok)
        if re.search(r"docker\s+system\s+prune|docker\s+(rm|kill|stop)\s+\$\(|xargs", lv): fail("LIVE", "the live script may only touch its own compose project")
        if re.search(r"(?m)^[^#\n]*\bdocker\s+compose\b", lv): fail("COMPOSE", "clickhouse-live.sh calls docker compose directly: use bootstrap/dc.sh")

    # ---------- CLIENT ----------
    cl = rd(M + "/CLIENT.md")
    um = re.search(r"\n\s*(clickhouse://\S+\?\S+)", cl)
    if not um: fail("CLIENT", "CLIENT.md must show a DSN with parameters")
    else:
        q = dict(kv.split("=", 1) for kv in um.group(1).split("?", 1)[1].split("&") if "=" in kv)
        if q.get("secure") != "true" or q.get("skip_verify", "false") != "false": fail("CLIENT", "the DSN must require verified TLS (secure=true, skip_verify=false)")
        for k in ("dial_timeout", "read_timeout"):
            if not re.fullmatch(r"\d+(ms|s)", q.get(k, "")) or q[k] in ("0s", "0ms"): fail("CLIENT", "the DSN needs %s > 0" % k)
        if ":9440/" not in um.group(1): fail("CLIENT", "the DSN must use the TLS native port 9440")
    for tok in ("async_insert", "wait_for_async_insert", "TOO_MANY_PARTS", "MEMORY_LIMIT_EXCEEDED", "insert_deduplicate", "readonly", "max_execution_time"):
        if tok not in cl: fail("CLIENT", "CLIENT.md must cover %s" % tok)

    # ---------- ALERTS / METRICS ----------
    rules = rd(O + "/alerts/clickhouse.rules.yml"); tests = rd(O + "/alerts/clickhouse.rules.test.yml"); rb = rd(O + "/RUNBOOK.md")
    req = {}
    for l in rd(O + "/required-metrics.txt").splitlines():
        if l.strip() and not l.lstrip().startswith("#"): req[l.split("#")[0].split()[0]] = "dashboard-only" in l
    blocks = re.split(r"^\s*-\s*alert:\s*", rules, flags=re.M)[1:]
    anchors = set(re.sub(r"[^a-z0-9 -]", "", h.strip().lower()).replace(" ", "-") for h in re.findall(r"^#+\s+(.*)$", rb, re.M))
    used = set(); names = []
    MET = re.compile(r"\b(ClickHouse(?:AsyncMetrics|Metrics|ProfileEvents)_\w+|clickhouse_backup_\w+|up)\b(?!\s*\()")
    for b in blocks:
        name = b.split()[0]; names.append(name)
        ex = re.findall(r"^\s*expr:\s*(.*)$", b, re.M)
        if len(ex) != 1 or ex[0].strip() in ("", "|", ">"): fail("METRICS", "%s: expr must be one line" % name); continue
        for mt in MET.findall(re.sub(r'"[^"]*"', "", ex[0])):
            used.add(mt)
            if mt not in req: fail("METRICS", "%s uses %s which is not in required-metrics.txt" % (name, mt))
        for a in ("severity", "summary", "description", "runbook"):
            if not re.search(r"^\s*%s:\s*\S" % a, b, re.M): fail("ALERT-TEST", "%s lacks the %s annotation/label" % (name, a))
        rbk = re.search(r"runbook:\s*\"?[^\"#\s]*#([a-z0-9-]+)", b)
        if not rbk or rbk.group(1) not in anchors: fail("RUNBOOK", "%s: runbook anchor is not a heading of RUNBOOK.md" % name)
    for mt, dash in req.items():
        if mt not in used and not dash: fail("METRICS", "%s is used by no alert and is not marked dashboard-only" % mt)
    ps = rd(O + "/prometheus.yml")
    if "clickhouse:9363" not in ps or "/metrics/backup" not in ps or "ca_file" not in ps or "password_file" not in ps: fail("METRICS", "prometheus.yml must scrape the built-in endpoint and the backup handler over verified TLS with a password FILE")
    cases = [(re.search(r"alertname:\s*(\w+)", c).group(1), "exp_alerts: []" in c) for c in re.split(r"^\s*-\s*eval_time:", tests, flags=re.M)[1:] if re.search(r"alertname:\s*(\w+)", c)]
    for n in names:
        if not any(a == n and not qq for a, qq in cases): fail("ALERT-TEST", "%s has no test where it fires" % n)
        if not any(a == n and qq for a, qq in cases): fail("ALERT-TEST", "%s has no test where it stays quiet" % n)
    if not names: fail("ALERT-TEST", "no alerts")
    for need_ in ("ClickHouseTooManyParts", "ClickHouseMergesSaturated", "ClickHouseMemoryLimitExceeded", "ClickHouseDiskLow", "ClickHouseTableReadonly", "ClickHouseInsertsDelayed", "ClickHouseBackupStale"):
        if need_ not in names: fail("ALERT-TEST", "alert %s is required" % need_)
    for h_ in ("insert batching", "replication queue", "async_insert"):
        if h_.lower() not in rb.lower(): fail("RUNBOOK", "RUNBOOK.md must cover %s" % h_)

    # ---------- RUNBOOK (README) ----------
    rm = rd(M + "/README.md")
    for tok in ("Apache-2.0", "OLTP", "ADD COLUMN", "_destructive.sql", "MIGRATE_ALLOW_DESTRUCTIVE", "TimescaleDB", "Keeper", "not transactional", "restore drill", "BACKUP DATABASE", "RESTORE DATABASE", "ESTIMATE", "chown", "async_insert", "Plans on synthetic data can differ"):
        if tok.lower() not in rm.lower(): fail("RUNBOOK", "README.md must document %s" % tok)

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
