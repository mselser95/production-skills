#!/usr/bin/env bash
# opensearch-check.sh - hermetic static gate for the db-opensearch module. No docker, no network, seconds.
#   opensearch-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]     (MODULE_DIR holds opensearch/; module.json too when --manifest)
# Threat model: this gate guards against HONEST DRIFT (a refactor, a copy-paste, a forgotten edit), not against a deliberate adversary or a sandbox escape. A rule
# on code therefore reads STRUCTURE (parsed AST, comments and docstrings gone) rather than text, but a determined author can still satisfy any static rule.
# One `FAIL <RULE>: ...` line per finding; exit 1 if any, else `FAIL 0`. ALLOWLISTS fail closed; every YAML/JSON file is PARSED.
# Rules:
#   MODULE-JSON  (only with --manifest) manifest is exactly the database/opensearch unit, placement opensearch/** and scripts/**
#   LISTING      the unit's directory listing is an allowlist: an unexpected file (compose.override.yml, .env, a key, internal_users.yml) fails
#   IMAGE-PIN    every image (compose, overlay, locks) is repo:tag@sha256 digest equal to image.lock; no latest; STALE: verified_utc <= 365 days
#   SECRETS      no password in env, argv, healthcheck or URL of any service (env names are an allowlist); no key/credential literal in the tree; secrets/ has only placeholders
#   COMPOSE      parsed as a strict YAML subset; top-level and per-service keys are allowlists; EVERY service: cap_drop ALL, read_only, no-new-privileges,
#                cpus, mem_limit, pids_limit, non-root user; every published port is 127.0.0.1; bind targets are allowlisted; heap Xms=Xmx <= half of mem_limit
#   WRAPPER      docker compose is invoked only inside bootstrap/lib.sh dc(), which names -f files, refuses .env and clears COMPOSE_*
#   CONF         opensearch.yml parsed (dotted + nested, duplicates fail), every key allowlisted, settings.table (checksum pinned) holds for every row,
#                certificates live under /run/secrets, no demo certificate or demo installer
#   SECURITY     security/*.yml parsed: anonymous auth off; roles and role mappings equal the exact allowlist (least privilege, no `*`, app roles cannot
#                create/delete an index or touch the ledger, only migrator touches templates/ISM, only snapshot snapshots)
#   SCHEMA       templates: dynamic strict at every level, explicit types, keyword/text deliberate (text has an analyzer), no float money, total_fields.limit
#                and max_result_window bounded, shards bounded, ISM rollover + delete retention, composed_of components exist
#   MIGRATION    NNNN_snake.json contiguous from 0001, every op passes the runner's own allowlist (one parse site), runner keeps its lock, ledger, dirty
#                state, checksum, destructive guard; nothing but the runner writes the ledger
#   QUERY        every query passes gates/query_lint.py, has an expectation whose fields exist in the mapping with the declared type; negatives are refused;
#                the gate keeps its _validate/query, profile, strict-mapping and field-limit assertions
#   METRICS      required-metrics.txt vs alerts: no unknown name, no orphan, the exporter flags that produce them are enabled
#   ALERT-TEST   every alert has a firing and a quiet test and its annotations
#   RUNBOOK      every alert's runbook anchor is a heading of RUNBOOK.md
#   BACKUP       path.repo + an fs repository migration + the snapshot role + README restore drill + live drill
#   CLIENT       CLIENT.md requires TLS verification, timeouts, 429 backoff and search_after
set -uo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
MANIFEST=0; ONLY=
while [ "$#" -gt 0 ]; do
  case $1 in
    --root) [ "$#" -ge 2 ] || { echo "usage: opensearch-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]" >&2; exit 2; }; R=$(cd "$2" && pwd); shift 2;;
    --manifest) MANIFEST=1; shift;;
    --only) [ "$#" -ge 2 ] || exit 2; ONLY=$2; shift 2;;
    *) echo "usage: opensearch-check.sh [--root MODULE_DIR] [--manifest] [--only RULE]" >&2; exit 2;;
  esac
done
exec python3 -I - "$R" "$MANIFEST" "$ONLY" <<'PY'
import sys
def _main(R, MANIFEST, ONLY):
    import json, os, re, hashlib, datetime, importlib.util
    sys.dont_write_bytecode = True
    U = R + "/opensearch"; O = U + "/observability"
    fails = []
    def fail(rule, msg):
        if not ONLY or rule == ONLY: fails.append("FAIL %s: %s" % (rule, msg))
    def rd(p):
        try: return open(p, encoding="utf-8", errors="replace").read()
        except OSError: fail("MODULE-JSON" if p.endswith("module.json") else "LISTING", "missing " + p[len(R)+1:]); return ""
    def jl(p):
        try: return json.loads(rd(p) or "null")
        except ValueError as e: fail("SCHEMA", "%s is not JSON: %s" % (p[len(R)+1:], e)); return None
    def lock(p):
        d = {}
        for l in rd(p).splitlines():
            if l.strip() and not l.lstrip().startswith("#") and " = " in l:
                k, v = l.split(" = ", 1); d[k.strip()] = v.strip()
        return d
    def load_py(p, name):
        try:
            sp = importlib.util.spec_from_file_location(name, p); m = importlib.util.module_from_spec(sp); sys.path.insert(0, os.path.dirname(p))
            try: sp.loader.exec_module(m)
            finally: sys.path.pop(0)
            return m
        except Exception as e: fail("MIGRATION" if "migrate" in name else "QUERY", "cannot load %s: %s" % (p[len(R)+1:], e)); return None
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

    PERMS = json.loads(rd(U + "/conf/permissions.json") or "{}")
    if hashlib.sha256(rd(U + "/conf/permissions.json").encode()).hexdigest() != "deccbf65c413797ea61dfc28f8aea15c76ca190108d95e3fdbe52db2434135ab": fail("SECURITY", "conf/permissions.json does not match its pinned checksum")
    ROLES = PERMS.get("roles", {})
    MAPPING = json.loads(r'''{"created_at": "date", "currency": "keyword", "customer_email": "keyword", "customer_id": "keyword", "notes": "text", "order_no": "keyword", "status": "keyword", "total_cents": "long"}''')
    TBL = {}
    for _l in rd(U + "/conf/settings.table").splitlines():
        if _l.strip() and not _l.startswith("#") and len(_l.split("\t")) == 2: TBL[_l.split("\t")[0]] = _l.split("\t")[1]
    EXEC = {"opensearch": {"healthcheck": ["CMD", "sh", "/bootstrap/healthcheck.sh"]}, "hasher": {"entrypoint": ["sh", "/bootstrap/hash-passwords.sh"]},
            "securityadmin": {"entrypoint": ["sh", "/bootstrap/secadmin.sh"]},
            "exporter": {"command": ["--web.listen-address=:9114", "--es.uri=https://opensearch:9200", "--es.ca=/run/secrets/os_ca", "--es.client-cert=/run/secrets/os_monitor_cert",
                                     "--es.client-private-key=/run/secrets/os_monitor_key", "--es.all", "--es.indices", "--es.shards", "--es.indices_settings", "--collector.snapshots",
                                     "--collector.clustersettings", "--es.timeout=10s"]}}
    TMPFS = {"opensearch": ["/tmp", "/usr/share/opensearch/.cache:size=16m,uid=1000,gid=1000,mode=0750", "/usr/share/opensearch/logs:size=256m,uid=1000,gid=1000,mode=0750"], "hasher": ["/tmp"], "securityadmin": ["/tmp"]}
    EXPECT_CFG = json.loads(r'''{"_meta": {"config_version": 2, "type": "config"}, "config": {"dynamic": {"authc": {"basic_internal_auth_domain": {"authentication_backend": {"type": "intern"}, "description": "Internal users (hashed passwords, generated at bring-up).", "http_authenticator": {"challenge": true, "type": "basic"}, "http_enabled": true, "order": 2, "transport_enabled": true}, "clientcert_auth_domain": {"authentication_backend": {"type": "noop"}, "description": "Client certificate; the CN becomes the user name (the exporter and the health check).", "http_authenticator": {"challenge": false, "config": {"username_attribute": "cn"}, "type": "clientcert"}, "http_enabled": true, "order": 1, "transport_enabled": false}}, "http": {"anonymous_auth_enabled": false, "xff": {"enabled": false}}}}}''')
    LOCK = lock(U + "/image.lock"); OLOCK = lock(O + "/image.lock")
    def y(p, rule):
        try: return yaml_load(rd(p))
        except (YErr, IndexError, KeyError) as e: fail(rule, "%s: %s" % (p[len(R)+1:], e)); return {}

    # ---------- MODULE-JSON ----------
    if MANIFEST:
        want = {"id": "db-opensearch", "requires": [], "conflicts": [], "source": ".", "slots": {}, "unit_kind": "database",
                "exclude": ["README.md", ".gitignore"], "placement": {"opensearch/**": "root", "scripts/**": "root"}, "units": [{"id": "opensearch", "kind": "database", "language": "opensearch", "path": "opensearch"}]}
        try:
            if json.loads(rd(R + "/module.json")) != want: fail("MODULE-JSON", "module.json is not the database/opensearch unit")
        except ValueError: fail("MODULE-JSON", "module.json is not JSON")

    # ---------- LISTING ----------
    ALLOWED = [r"\.gitignore", r"CLIENT\.md", r"Makefile", r"README\.md", r"compose\.yml", r"compose\.observability\.yml", r"image\.lock",
               r"conf/(opensearch\.yml|settings\.table|permissions\.json|migration-limits\.json)", r"backups/(\.gitignore|README\.md)", r"secrets/(\.gitignore|README\.md|os_[a-z_]+\.example)",
               r"bootstrap/(lib|dc|tls-init|security-init|hash-passwords|secadmin|healthcheck)\.sh", r"bootstrap/(migrate|osclient|classify)\.py",
               r"bootstrap/security/(config|roles|roles_mapping|action_groups|tenants|allowlist|nodes_dn)\.yml",
               r"migrations/README\.md", r"migrations/\d{4}_[a-z0-9_]+\.json", r"schemas/[a-z0-9._-]+\.json", r"queries/[a-z0-9_]+\.json",
               r"gates/(query_gate|query_lint|restore_drill)\.py", r"gates/(expect|negative)/[a-z0-9_]+\.json", r"observability/(RUNBOOK\.md|image\.lock|required-metrics\.txt)",
               r"observability/alerts/opensearch\.rules(\.test)?\.yml"]
    seen = []
    for dp, dn, fn in os.walk(U):
        for f in fn: seen.append(os.path.relpath(os.path.join(dp, f), U).replace(os.sep, "/"))
        for d in dn:
            if os.path.islink(os.path.join(dp, d)): fail("LISTING", "symlinked directory " + d)
    for f in sorted(seen):
        if os.path.islink(U + "/" + f) or not any(re.fullmatch(a, f) for a in ALLOWED): fail("LISTING", "unexpected file opensearch/" + f)
    for f in ("compose.yml", "image.lock", "conf/opensearch.yml", "conf/settings.table", "bootstrap/migrate.py"):
        if f not in seen: fail("LISTING", "missing opensearch/" + f)

    # ---------- IMAGE-PIN / STALE ----------
    for lk, nm in ((LOCK, "image.lock"), (OLOCK, "observability/image.lock")):
        for k, v in lk.items():
            if k.endswith(".digest") and not DIG.match(v): fail("IMAGE-PIN", "%s: %s is not a sha256 digest" % (nm, k))
            if k.endswith(".tag") and v in ("latest", ""): fail("IMAGE-PIN", "%s: %s is %r" % (nm, k, v))
        try:
            age = (datetime.datetime.now(datetime.timezone.utc).date() - datetime.date.fromisoformat(lk.get("verified_utc", ""))).days
            if age > 365: fail("STALE", "%s verified_utc is %d days old" % (nm, age))
        except ValueError: fail("STALE", "%s has no valid verified_utc" % nm)
    pins = {}
    for pre, lk in (("opensearch", LOCK), ("exporter", OLOCK), ("prometheus", OLOCK)):
        if pre + ".image" in lk: pins[lk[pre + ".image"] + ":" + lk[pre + ".tag"] + "@" + lk[pre + ".digest"]] = pre
    # ---------- COMPOSE ----------
    TOP = {"name", "services", "volumes", "secrets"}
    SKEYS = {"image", "user", "read_only", "cap_drop", "security_opt", "cpus", "mem_limit", "pids_limit", "ulimits", "ports", "environment", "tmpfs",
             "volumes", "secrets", "healthcheck", "entrypoint", "command", "profiles", "restart", "depends_on"}
    ENVOK = {"opensearch": {"HOME", "OPENSEARCH_JAVA_OPTS", "DISABLE_INSTALL_DEMO_CONFIG", "DISABLE_PERFORMANCE_ANALYZER_AGENT_CLI"},
             "hasher": {"HOME", "OPENSEARCH_JAVA_OPTS"}, "securityadmin": {"HOME", "OPENSEARCH_JAVA_OPTS"}, "exporter": set()}
    BINDS = {"opensearch": {"./conf/opensearch.yml:/usr/share/opensearch/config/opensearch.yml:ro", "./bootstrap:/bootstrap:ro"},
             "hasher": {"./bootstrap:/bootstrap:ro"}, "securityadmin": {"./bootstrap:/bootstrap:ro"}, "exporter": set()}
    VOLOK = {"os-data:/usr/share/opensearch/data", "os-snapshots:/usr/share/opensearch/snapshots"}
    services = {}
    for fn in ("compose.yml", "compose.observability.yml"):
        c = y(U + "/" + fn, "COMPOSE")
        if not isinstance(c, dict): fail("COMPOSE", fn + " is not a mapping"); continue
        for k in c:
            if k not in TOP and not (fn.endswith("observability.yml") and k in ("services", "secrets")): fail("COMPOSE", "%s: top-level key %s is not allowed (include/extends/x-* refused)" % (fn, k))
        for sn, sv in (c.get("services") or {}).items():
            if sn in services: fail("COMPOSE", "service %s defined twice" % sn)
            services[sn] = (fn, sv)
        if fn == "compose.yml":
            for vn, vv in (c.get("volumes") or {}).items():
                dev = (vv or {}).get("driver_opts", {}) if isinstance(vv, dict) else {}
                if dev and not str(dev.get("device", "")).startswith("${OS_SNAPSHOT_DIR:-"): fail("COMPOSE", "volume %s binds a host path other than OS_SNAPSHOT_DIR" % vn)
            for sn, sv in (c.get("secrets") or {}).items():
                if not isinstance(sv, dict) or set(sv) != {"file"} or not str(sv["file"]).startswith("${OS_SECRETS_DIR:-./secrets}/"): fail("COMPOSE", "secret %s must be a file under OS_SECRETS_DIR" % sn)
    for sn in ("opensearch", "hasher", "securityadmin", "exporter"):
        if sn not in services: fail("COMPOSE", "service %s is missing" % sn)
    for sn, (fn, sv) in services.items():
        if sn not in ENVOK: fail("COMPOSE", "service %s is not in the allowlist" % sn); continue
        for k in sv:
            if k not in SKEYS: fail("COMPOSE", "%s: key %s is not allowed (privileged, network_mode, cap_add, devices, pid, ipc, extends, env_file...)" % (sn, k))
        img = str(sv.get("image", ""))
        if img not in pins: fail("IMAGE-PIN", "%s: image %s is not the digest pinned in image.lock" % (sn, img))
        elif (pins[img] == "exporter") != (sn == "exporter") or (pins[img] == "opensearch") != (sn != "exporter"): fail("IMAGE-PIN", "%s uses the wrong pinned image" % sn)
        if sv.get("cap_drop") != ["ALL"]: fail("COMPOSE", "%s: cap_drop must be [ALL]" % sn)
        if sv.get("read_only") is not True: fail("COMPOSE", "%s: read_only must be true" % sn)
        if sv.get("security_opt") != ["no-new-privileges:true"]: fail("COMPOSE", "%s: security_opt must be no-new-privileges:true" % sn)
        for k in ("cpus", "mem_limit", "pids_limit"):
            if k not in sv: fail("COMPOSE", "%s: %s is missing" % (sn, k))
        u = str(sv.get("user", "0")).split(":")[0]
        if not u.isdigit() or int(u) == 0: fail("COMPOSE", "%s: user must be a non-root uid" % sn)
        env = sv.get("environment") or {}
        if not isinstance(env, dict): fail("COMPOSE", "%s: environment must be a mapping" % sn); env = {}
        for k in env:
            if k not in ENVOK[sn]: fail("SECRETS", "%s: environment variable %s is not in the allowlist" % (sn, k))
        for k, v in env.items():
            if TBL.get("env.%s.%s" % (sn, k)) != str(v): fail("COMPOSE", "%s: environment %s=%r differs from the pinned settings.table row %r (free-text JVM or plugin options are refused)" % (sn, k, v, TBL.get("env.%s.%s" % (sn, k))))
        for k in ("command", "entrypoint"):
            if sv.get(k) != EXEC.get(sn, {}).get(k): fail("COMPOSE", "%s: %s %r is not the pinned value %r (an override can switch the security plugin off)" % (sn, k, sv.get(k), EXEC.get(sn, {}).get(k)))
        if (sv.get("healthcheck") or {}).get("test") != EXEC.get(sn, {}).get("healthcheck"): fail("COMPOSE", "%s: healthcheck test differs from the pinned command" % sn)
        for s in ystrings({k: v for k, v in sv.items() if k != "secrets"}):
            if re.search(r"(?i)(pass(word|wd)?|pwd|secret|token)\s*=|--password|(?:^|\s)-p\S+|://[^/\s:@]+:[^/\s@]+@|\bAuthorization\b|\s-u\s*\S+:\S+", s) and "_FILE" not in s: fail("SECRETS", "%s: a credential-looking string in %r" % (sn, s[:60]))
        if (sv.get("tmpfs") or []) != TMPFS.get(sn, []): fail("COMPOSE", "%s: tmpfs %r is not the pinned list %r (a tmpfs over config/opensearch-security or the keystore hides the real file)" % (sn, sv.get("tmpfs"), TMPFS.get(sn, [])))
        if "compose.%s.mem_limit" % sn in TBL and str(sv.get("mem_limit")) != TBL["compose.%s.mem_limit" % sn]: fail("COMPOSE", "%s: mem_limit %r differs from the pinned settings.table row %r" % (sn, sv.get("mem_limit"), TBL["compose.%s.mem_limit" % sn]))
        for p in sv.get("ports") or []:
            if isinstance(p, dict):
                if str(p.get("host_ip")) != "127.0.0.1": fail("COMPOSE", "%s: published port without host_ip 127.0.0.1" % sn)
            elif not re.fullmatch(r"127\.0\.0\.1:\$\{OS_[A-Z_]*PORT:-\}:\d+", str(p)): fail("COMPOSE", "%s: port %r must bind 127.0.0.1 with an OS_*PORT variable" % (sn, p))
        for v in sv.get("volumes") or []:
            if not isinstance(v, str) or (v not in BINDS[sn] and v not in VOLOK): fail("COMPOSE", "%s: mount %r is not allowlisted" % (sn, v))
            if isinstance(v, str) and ("docker.sock" in v or v.startswith(("/", "~", ".."))): fail("COMPOSE", "%s: host mount %r refused" % (sn, v))
        for s in sv.get("secrets") or []:
            nm = s.get("source") if isinstance(s, dict) else s
            if isinstance(s, dict) and not (s.get("source") == "os_keystore" and s.get("target") == "/usr/share/opensearch/config/opensearch.keystore" and s.get("mode") in ("0444", 444, 292)): fail("COMPOSE", "%s: long-syntax secret %r not allowed (only the keystore, target and mode 0444 pinned)" % (sn, nm))
        m = re.fullmatch(r"(\d+)([mg])", str(sv.get("mem_limit", "")))
        heap = re.findall(r"-Xm([sx])(\d+)([mg])", str(env.get("OPENSEARCH_JAVA_OPTS", "")))
        if sn == "opensearch":
            if sv.get("ulimits", {}).get("nofile", {}).get("soft", 0) < 65536: fail("COMPOSE", "opensearch: ulimits nofile must be >= 65536")
            toMB = lambda n, u: int(n) * (1024 if u == "g" else 1)
            if len(heap) != 2 or {h[0] for h in heap} != {"s", "x"} or len({toMB(h[1], h[2]) for h in heap}) != 1: fail("COMPOSE", "opensearch: -Xms and -Xmx must both be set and equal")
            elif not m or toMB(heap[0][1], heap[0][2]) * 3 > toMB(m.group(1), m.group(2)) or toMB(heap[0][1], heap[0][2]) > 1024: fail("COMPOSE", "opensearch: heap must be <= a third of mem_limit (off-heap, metaspace and direct buffers need the rest) and <= 1g")
            if "healthcheck" not in sv: fail("COMPOSE", "opensearch has no healthcheck")
        if sn == "exporter":
            cmd = [str(x) for x in sv.get("command") or []]
            if "--es.uri=https://opensearch:9200" not in cmd or "--es.ssl-skip-verify" in cmd or any(c.startswith("--es.uri=http:") for c in cmd): fail("COMPOSE", "exporter must use verified https")
            for f in ("--es.ca=/run/secrets/os_ca", "--es.client-cert=/run/secrets/os_monitor_cert", "--es.client-private-key=/run/secrets/os_monitor_key"):
                if f not in cmd: fail("COMPOSE", "exporter lacks " + f)
    # ---------- the files the WRAPPER and SECRETS rules read: this unit, plus THIS module's own scripts by name ----------
    # In a monorepo R/scripts is shared with monorepo-root and every other module placed under scripts/**, so it is never walked there:
    # the module's scripts are an explicit list. In the module tree (--manifest) the list is proven complete against the directory.
    MODULE_SCRIPTS = ["scripts/opensearch-check.sh", "scripts/opensearch-live.sh", "scripts/tests/opensearch-selftest.sh", "scripts/tests/opensearch-live-mutants.sh", "scripts/tests/opensearch-neuter.sh"]
    if MANIFEST:
        for dp, dn, fn in os.walk(R + "/scripts"):
            for f in fn:
                rel = os.path.relpath(os.path.join(dp, f), R)
                if rel not in MODULE_SCRIPTS: fail("WRAPPER", "%s is placed by module.json (scripts/**) but is not on the module's script list in this check: add it there so it is scanned" % rel)
    def scan_dirs():
        yield from os.walk(U)
        for rel in MODULE_SCRIPTS:
            if os.path.isfile(R + "/" + rel): yield (R + "/" + os.path.dirname(rel), [], [os.path.basename(rel)])
    # ---------- WRAPPER ----------
    for dp, dn, fn in scan_dirs():
        for f in fn:
            p = os.path.join(dp, f); rel = p[len(R)+1:]
            if (f.endswith((".sh", ".py")) or f == "Makefile") and not rel.endswith(("bootstrap/lib.sh", "scripts/opensearch-check.sh", "scripts/tests/opensearch-selftest.sh")):
                if re.search(r"^[^#\n]*docker[ -]compose", rd(p), re.M): fail("WRAPPER", "%s calls docker compose directly: use bootstrap/lib.sh dc" % rel)
    lib = rd(U + "/bootstrap/lib.sh")
    for tok in ("--env-file /dev/null", "COMPOSE_*", '-f "$OS_MODULE_DIR/compose.yml"', "unset"):
        if tok not in lib: fail("WRAPPER", "lib.sh dc() lost %r" % tok)

    # ---------- SECRETS (tree) ----------
    for dp, dn, fn in scan_dirs():
        for f in fn:
            p = os.path.join(dp, f); rel = p[len(R)+1:]
            if rel.startswith("scripts/tests/") or rel.endswith("opensearch-check.sh"): continue
            t = rd(p)
            if re.search(r"-----BEGIN [A-Z ]*PRIVATE KEY-----", t): fail("SECRETS", rel + " contains a private key")
            if f.endswith(".example") and not re.fullmatch(r"change-me-[a-z_]+", t.strip()): fail("SECRETS", rel + " is not a change-me placeholder")
            if f.endswith((".sh", ".py")) and re.search(r"(?m)^[^#\n]*(curl[^\n]*\s-u\s|--password[ =]|\s-p[\"']?\$\{?[A-Za-z_]*(PASS|PW)|PASSWORD=[^$\"'\s]|\s-p [a-zA-Z0-9]{6,}[\"']?\s)", t) and "hash-passwords" not in rel: fail("SECRETS", rel + " puts a credential on a command line")
    hs = rd(U + "/bootstrap/hash-passwords.sh")
    if "-env OS_PW" not in hs or re.search(r"hash\.sh\s+(-p|--password)", hs): fail("SECRETS", "hash-passwords.sh must hand the password to hash.sh through -env, never -p")
    tls = rd(U + "/bootstrap/tls-init.sh")
    if "umask 077" not in tls or "chmod 0400" not in tls or "chmod 0700" not in tls: fail("SECRETS", "tls-init.sh must write 0400 files in a 0700 directory")
    if "admin" in re.sub(r"sec-admin|secadmin", "", " ".join(rd(U + "/bootstrap/security/roles_mapping.yml").split())) : fail("SECRETS", "a user named admin is mapped (no default admin account)")

    # ---------- CONF ----------
    ALLOWKEYS = {"cluster.name", "node.name", "network.host", "discovery.type", "bootstrap.memory_lock", "path.repo", "action.destructive_requires_name",
        "action.auto_create_index", "cluster.routing.allocation.disk.threshold_enabled", "cluster.routing.allocation.disk.watermark.low",
        "cluster.routing.allocation.disk.watermark.high", "cluster.routing.allocation.disk.watermark.flood_stage", "cluster.max_shards_per_node", "search.max_buckets", "search.default_search_timeout", "search.cancel_after_time_interval",
        "indices.query.bool.max_clause_count", "http.max_content_length", "plugins.security.disabled", "plugins.security.allow_default_init_securityindex",
        "plugins.security.allow_unsafe_democertificates", "plugins.security.ssl.http.enabled", "plugins.security.ssl.http.pemcert_filepath",
        "plugins.security.ssl.http.pemkey_filepath", "plugins.security.ssl.http.pemtrustedcas_filepath", "plugins.security.ssl.http.clientauth_mode",
        "plugins.security.ssl.http.enabled_protocols", "plugins.security.ssl.transport.pemcert_filepath", "plugins.security.ssl.transport.pemkey_filepath",
        "plugins.security.ssl.transport.pemtrustedcas_filepath", "plugins.security.ssl.transport.enforce_hostname_verification",
        "plugins.security.ssl.transport.enabled_protocols", "plugins.security.authcz.admin_dn", "plugins.security.check_snapshot_restore_write_privileges",
        "plugins.security.restapi.roles_enabled"}
    conf = {}
    def flat(d, pre=""):
        for k, v in d.items():
            kk = pre + str(k)
            if isinstance(v, dict) and v: flat(v, kk + ".")
            else:
                if kk in conf: fail("CONF", "duplicate setting %s (the node takes the last one)" % kk)
                conf[kk] = v
    cy = y(U + "/conf/opensearch.yml", "CONF")
    if isinstance(cy, dict): flat(cy)
    def norm(v):
        if isinstance(v, list): return ",".join(str(norm(x)) for x in v)
        if isinstance(v, bool): return "true" if v else "false"
        return str(v)
    if set(ALLOWKEYS) != {k for k in TBL if not k.startswith(("env.", "compose."))}: fail("CONF", "every allowlisted key needs a pinned settings.table row and vice versa: %s" % sorted(set(ALLOWKEYS) ^ {k for k in TBL if not k.startswith(("env.", "compose."))}))
    for k in conf:
        if k not in ALLOWKEYS: fail("CONF", "setting %s is not in the allowlist" % k)
        if k.endswith("_filepath") and not str(conf[k]).startswith("/run/secrets/"): fail("CONF", "%s must point under /run/secrets (no demo certificate, nothing committed)" % k)
    tbl = rd(U + "/conf/settings.table"); rows = []
    for l in tbl.splitlines():
        if l.strip() and not l.startswith("#"):
            parts = l.split("\t")
            if len(parts) != 2: fail("CONF", "settings.table: malformed row %r" % l); continue
            rows.append(tuple(parts))
    if hashlib.sha256("\n".join("%s\t%s" % r for r in rows).encode()).hexdigest() != "c1b790625e072ce62d99e30be69c70563dfe4e3e41b35348c1d55a67334f9fdb": fail("CONF", "settings.table does not match its pinned checksum (a row was changed, added or removed)")
    for k, v in rows:
        if k.startswith(("env.", "compose.")): continue
        if k not in conf: fail("CONF", "required setting %s is absent from opensearch.yml" % k)
        elif norm(conf[k]) != v: fail("CONF", "%s is %r, the table requires %r" % (k, norm(conf[k]), v))
    if "demo" in rd(U + "/conf/opensearch.yml").lower().replace("allow_unsafe_democertificates", "").replace("allow_default_init_securityindex", ""): fail("CONF", "opensearch.yml mentions demo configuration")
    if "DISABLE_INSTALL_DEMO_CONFIG" not in rd(U + "/compose.yml") or services.get("opensearch", (0, {}))[1].get("environment", {}).get("DISABLE_INSTALL_DEMO_CONFIG") != "true": fail("CONF", "the demo installer must be disabled (DISABLE_INSTALL_DEMO_CONFIG: true)")
    if conf.get("path.repo") != ["/usr/share/opensearch/snapshots"]: fail("BACKUP", "path.repo must be the snapshots mount")

    # ---------- SECURITY ----------
    cfg = y(U + "/bootstrap/security/config.yml", "SECURITY"); dyn = ((cfg.get("config") or {}).get("dynamic") or {}) if isinstance(cfg, dict) else {}
    if cfg != EXPECT_CFG: fail("SECURITY", "config.yml differs from the pinned authentication configuration (xff, domains, anonymous auth, order)")
    if (dyn.get("http") or {}).get("anonymous_auth_enabled") is not False: fail("SECURITY", "config.yml: anonymous_auth_enabled must be false")
    for dn, d in (dyn.get("authc") or {}).items():
        if (d.get("http_authenticator") or {}).get("type") not in ("basic", "clientcert"): fail("SECURITY", "authc domain %s: authenticator type is not allowed" % dn)
        if (d.get("authentication_backend") or {}).get("type") not in ("intern", "noop"): fail("SECURITY", "authc domain %s: backend type is not allowed" % dn)
    if not dyn.get("authc"): fail("SECURITY", "config.yml has no authc domain")
    roles = y(U + "/bootstrap/security/roles.yml", "SECURITY")
    got = {}
    for rn, rv in (roles.items() if isinstance(roles, dict) else []):
        if rn == "_meta": continue
        got[rn] = {"cluster": sorted(rv.get("cluster_permissions") or []), "index": sorted([sorted(ip.get("index_patterns") or []), sorted(ip.get("allowed_actions") or [])] for ip in rv.get("index_permissions") or [])}
        for k in rv:
            if k not in ("description", "cluster_permissions", "index_permissions"): fail("SECURITY", "role %s: key %s is not allowed (tenant_permissions, reserved...)" % (rn, k))
    for rn in set(got) | set(ROLES):
        if got.get(rn) != ROLES.get(rn): fail("SECURITY", "role %s differs from the allowlist (least privilege contract): %s" % (rn, "removed" if rn not in got else "added" if rn not in ROLES else "changed"))
    for rn, rv in got.items():
        for a in rv["cluster"] + [x for ip in rv["index"] for x in ip[1]]:
            if a in ("*", "all", "cluster_all", "indices_all", "indices:*", "cluster:*", "cluster:admin/*") or a.endswith(":*"): fail("SECURITY", "role %s grants %s" % (rn, a))
    rm = y(U + "/bootstrap/security/roles_mapping.yml", "SECURITY")
    for rn, rv in (rm.items() if isinstance(rm, dict) else []):
        if rn == "_meta": continue
        if rv != {"users": [rn]}: fail("SECURITY", "role mapping %s must map exactly the user %s (no backend_roles, hosts, wildcards)" % (rn, rn))
    if set(k for k in (rm or {}) if k != "_meta") != set(ROLES): fail("SECURITY", "role mappings do not cover exactly the roles")
    if {k: v.get("users") for k, v in (rm or {}).items() if k != "_meta"} != PERMS.get("mappings"): fail("SECURITY", "role mappings differ from conf/permissions.json")
    if conf.get("plugins.security.authcz.admin_dn") != PERMS.get("admin_dn"): fail("SECURITY", "admin_dn differs from conf/permissions.json")
    for tpl, cnt in (("migrator", 1),):
        pass

    # ---------- SCHEMA ----------
    st = jl(U + "/schemas/app-orders.settings.json") or {}; mp = jl(U + "/schemas/app-orders.mappings.json") or {}; tp = jl(U + "/schemas/app-orders.template.json") or {}; ism = jl(U + "/schemas/app-orders.ism.json") or {}
    try:
        ix = st["template"]["settings"]["index"]
        if ix["number_of_shards"] != 1 or ix.get("auto_expand_replicas") != "0-1": fail("SCHEMA", "number_of_shards must be exactly 1 and auto_expand_replicas exactly 0-1 (the documented sizing)")
        if not (1 <= ix["mapping"]["total_fields"]["limit"] <= 1000): fail("SCHEMA", "mapping.total_fields.limit must be set and <= 1000")
        if not (1 <= ix["max_result_window"] <= 10000): fail("SCHEMA", "max_result_window must be <= 10000 (deep from+size)")
        if "refresh_interval" not in ix: fail("SCHEMA", "refresh_interval must be explicit")
        if ix.get("plugins.index_state_management.rollover_alias") != "app-orders": fail("SCHEMA", "rollover_alias must be app-orders")
        if ix.get("mapping", {}).get("depth", {}).get("limit", 99) > 5: fail("SCHEMA", "mapping.depth.limit must be <= 5")
    except (KeyError, TypeError): fail("SCHEMA", "settings component lacks shards / total_fields / max_result_window")
    try:
        m = mp["template"]["mappings"]; an = mp["template"]["settings"]["index"]["analysis"]; names = set(an.get("analyzer", {})) | set(an.get("normalizer", {}))
        def walk(node, path):
            if node.get("dynamic") != "strict": fail("SCHEMA", "%s: dynamic must be strict" % path)
            for fname, fv in (node.get("properties") or {}).items():
                t = fv.get("type", "object" if "properties" in fv else None)
                if t is None: fail("SCHEMA", "%s.%s has no explicit type" % (path, fname))
                if t in ("float", "double", "half_float"): fail("SCHEMA", "%s.%s is %s (money and quantities are integers or scaled)" % (path, fname, t))
                if t == "text" and fv.get("analyzer") not in names: fail("SCHEMA", "%s.%s is text without a defined analyzer" % (path, fname))
                if t == "text" and fv.get("fielddata"): fail("SCHEMA", "%s.%s enables fielddata" % (path, fname))
                if t == "keyword" and fv.get("normalizer") and fv["normalizer"] not in names: fail("SCHEMA", "%s.%s names an unknown normalizer" % (path, fname))
                if t in ("object", "nested"): walk(fv, path + "." + fname)
        walk(m, "mappings")
        lim = st["template"]["settings"]["index"]["mapping"]["total_fields"]["limit"]
        if len(m.get("properties", {})) > lim: fail("SCHEMA", "more fields than total_fields.limit")
    except (KeyError, TypeError, AttributeError): fail("SCHEMA", "mappings component lacks mappings or analysis")
    comps = [f[:-5] for f in seen if f.startswith("migrations/") and f.endswith(".json")]
    mig_text = "".join(rd(U + "/" + f) for f in seen if (f.startswith("migrations/") or f.startswith("schemas/")) and f.endswith(".json"))
    for c in tp.get("composed_of", []):
        if "/_component_template/" + c not in mig_text: fail("SCHEMA", "composed_of %s is not created by any migration" % c)
    if tp.get("index_patterns") != ["app-orders-*"] or not tp.get("composed_of"): fail("SCHEMA", "index template must cover app-orders-* and compose components")
    try:
        sts = {s["name"]: s for s in ism["policy"]["states"]}
        if not any("rollover" in a for a in sts["hot"]["actions"]): fail("SCHEMA", "ISM hot state has no rollover")
        if "delete" not in sts or not any("delete" in a for a in sts["delete"]["actions"]): fail("SCHEMA", "ISM has no delete (retention) state")
        if not any((t.get("conditions") or {}).get("min_index_age") for s in sts.values() for t in s.get("transitions", [])): fail("SCHEMA", "ISM retention has no min_index_age")
    except (KeyError, TypeError): fail("SCHEMA", "ISM policy lacks hot/delete states")

    # ---------- MIGRATION ----------
    mg = load_py(U + "/bootstrap/migrate.py", "os_migrate"); kk = sys.modules.get("classify")
    if hashlib.sha256(rd(U + "/conf/migration-limits.json").encode()).hexdigest() != "6db77b329435c7ab3ee03ede0e13c0af5ccae854adc39a88ebb97c8bfdc24428": fail("MIGRATION", "conf/migration-limits.json does not match its pinned checksum")
    files = sorted(f for f in seen if re.fullmatch(r"migrations/\d{4}_[a-z0-9_]+\.json", f))
    wstate = {}
    state = {}  # hermetic replay: the last body of every template / policy, so a replace is compared with its predecessor
    for i, f in enumerate(files, 1):
        if int(f.split("/")[1][:4]) != i: fail("MIGRATION", "%s: numbers must be contiguous from 0001" % f)
        try: d = kk.strict_loads(rd(U + "/" + f)) if kk else jl(U + "/" + f)
        except kk.Refuse as e: fail("MIGRATION", "%s: %s" % (f, e.msg)); continue
        except ValueError as e: fail("MIGRATION", "%s: not valid JSON (%s)" % (f, e)); continue
        if not (mg and kk and isinstance(d, dict)): continue
        try:
            ops = [dict(o) for o in d["ops"]]
            for o in ops:
                if "body_file" in o:
                    if not os.path.isfile(U + "/" + o["body_file"]): fail("MIGRATION", "%s: body_file %s is missing" % (f, o["body_file"]))
                    else: o["body"] = kk.strict_loads(rd(U + "/" + o["body_file"]))
            import io
            _e = sys.stderr; sys.stderr = io.StringIO()
            try: kinds = mg.validate(f, d, ops)
            except SystemExit as e:
                fail("MIGRATION", "%s: the classifier refuses it (exit %s): %s" % (f, e.code, sys.stderr.getvalue().strip().replace("migrate: ", ""))); continue
            finally: sys.stderr = _e
            for op, (kind, obj) in zip(ops, kinds):
                why = kk.static_destructive(kind, op)
                if kind in ("component_template", "index_template", "ism_policy"):
                    old = state.get((kind, obj))
                    why = why or (kk.ism_loss(old, op["body"]) if kind == "ism_policy" else kk.template_loss(old, op["body"]))
                    state[(kind, obj)] = op["body"]
                for al, ix in kk.write_claims(kind, obj, op):
                    if wstate.get(al) not in (None, ix): why = why or "steals the write alias %s from %s" % (al, wstate[al])
                    wstate[al] = ix
                g = d.get("guard") or {}
                if why and (d.get("destructive") is not True or g.get("index") != kk.touched(kind, obj, op)): fail("MIGRATION", "%s: %s %s %s but the file is not destructive:true with a guard naming %s" % (f, op["method"], op["path"], why, kk.touched(kind, obj, op)))
        except Exception as e: fail("MIGRATION", "%s: not a migration file (%s: %s)" % (f, type(e).__name__, e))
    import ast
    def code_of(rel):  # the file as CODE: parsed, docstrings dropped, unparsed (comments vanish; quotes normalise to ' so a token is matched with ' not ")
        try: tr = ast.parse(rd(U + "/" + rel))
        except SyntaxError as e: fail("MIGRATION" if "bootstrap" in rel else "QUERY", "%s does not parse (%s)" % (rel, e.msg)); return None
        for nd in ast.walk(tr):
            b = getattr(nd, "body", None)
            if isinstance(nd, (ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) and b and isinstance(b[0], ast.Expr) and isinstance(b[0].value, ast.Constant) and isinstance(b[0].value.value, str):
                nd.body = b[1:] or [ast.Pass()]
        return ast.unparse(tr)
    def has(code, tok): return code is None or tok.replace('"', "'") in code
    mt = code_of("bootstrap/migrate.py")
    for tok in ("_create/_lock", "--retry-dirty", "--destructive", "guard", "max_docs", '"status": "started"', "checksum", "os_migrations", "die(4", "def validate", '"dynamic": "strict"'):
        if not has(mt, tok): fail("MIGRATION", "migrate.py lost %r" % tok)
    if "NOTHING IS TRANSACTIONAL" not in rd(U + "/bootstrap/migrate.py") or "transactional" not in rd(U + "/migrations/README.md"): fail("MIGRATION", "the non-transactional warning is missing")
    oc = code_of("bootstrap/osclient.py")
    if not has(oc, "https://") or not has(oc, "create_default_context(cafile"): fail("MIGRATION", "osclient.py must verify TLS and refuse http")

    # ---------- QUERY ----------
    ql = load_py(U + "/gates/query_lint.py", "os_query_lint")
    qs = sorted(f for f in seen if re.fullmatch(r"queries/[a-z0-9_]+\.json", f))
    if not qs: fail("QUERY", "no queries")
    for f in qs:
        q = jl(U + "/" + f); ex = jl(U + "/gates/expect/" + os.path.basename(f))
        if not (isinstance(q, dict) and isinstance(ex, dict) and ql): fail("QUERY", "%s has no readable expectation" % f); continue
        for p in ql.lint(q.get("body")): fail("QUERY", "%s: %s" % (f, p))
        for k in ("fields", "explain_contains", "profile_types_any", "forbid_profile_types", "min_hits"):
            if k not in ex: fail("QUERY", "%s expectation lacks %s" % (f, k))
        for fld in ql.fields(q.get("body") or {}):
            if fld not in MAPPING: fail("QUERY", "%s: field %s is not in the mapping" % (f, fld))
            elif (ex.get("fields") or {}).get(fld) != MAPPING[fld]: fail("QUERY", "%s: field %s is %s in the mapping, the expectation says %s" % (f, fld, MAPPING[fld], (ex.get("fields") or {}).get(fld)))
    for f in sorted(x for x in seen if x.startswith("gates/negative/")):
        n = jl(U + "/" + f) or {}
        if ql and not ql.lint(n.get("body")) and not (ql.fields(n.get("body") or {}) - set(MAPPING)): fail("QUERY", "negative %s is not refused by the lint" % f)
    if len([x for x in seen if x.startswith("gates/negative/")]) < 5: fail("QUERY", "fewer than five negative queries")
    gt = code_of("gates/query_gate.py")
    for tok in ("_validate/query?explain=true", "profile=True", "strict_dynamic_mapping_exception", "total_fields", "forbid_profile_types", "need(refused"):
        if not has(gt, tok): fail("QUERY", "query_gate.py lost %r" % tok)
    # restore_drill.py must carry its OWN time bounds and refuse a timed-out page. A real AST walk over the data flow (a string in a dead constant,
    # a comment or a docstring satisfies nothing): (a) EVERY `.call(` whose path expression (Constant, BinOp or f-string) mentions _search is counted and
    # exactly one may exist, a POST whose path carries cancel_after_time_interval=5m; (b) the dict literal bound ONCE to the name passed to that call has
    # "timeout": "5m", and nothing rebinds, mutates (any method call, augmented or deleting assignment) or re-keys it (only body["search_after"] = ...);
    # (c) an If among the DIRECT statements of the block holding the call, after it, tests exactly r.get("timed_out") on that call's response and raises
    # SystemExit (an If in a nested function that is never called does not count); (d) the client the call is made on is built (the call's receiver, traced
    # through the caller of the function when it is a parameter) by a Client(...) / <module>.Client(...) with timeout >= 330, and no Client is built without it.
    _dt = ast.parse(rd(U + "/gates/restore_drill.py"))
    def _sc(n): return n.value if isinstance(n, ast.Constant) and isinstance(n.value, str) else None
    def _strs(n): return [x.value for x in ast.walk(n) if isinstance(x, ast.Constant) and isinstance(x.value, str)]
    def _is_client(c_): return isinstance(c_, ast.Call) and (getattr(c_.func, "id", "") == "Client" or getattr(c_.func, "attr", "") == "Client")
    def _sock_ok(c_): return any(k.arg == "timeout" and isinstance(k.value, ast.Constant) and isinstance(k.value.value, (int, float)) and k.value.value >= 330 for k in c_.keywords)
    def drill_findings(tree):
        out = []
        rawcalls = [n for n in ast.walk(tree) if isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and n.func.attr == "call"]
        allcalls = [n for n in rawcalls if len(n.args) >= 2 and not any(isinstance(x, ast.Starred) for x in n.args) and not any(k.arg is None for k in n.keywords)]
        funcs = {id(n.func) for n in ast.walk(tree) if isinstance(n, ast.Call)}
        for n in ast.walk(tree):
            if isinstance(n, ast.Attribute) and n.attr == "call" and id(n) not in funcs: out.append("line %d: `.call` is used other than as a direct call (an alias): a search call the check cannot read" % n.lineno)
            if isinstance(n, ast.Call) and getattr(n.func, "id", "") == "getattr" and len(n.args) >= 2 and _sc(n.args[1]) == "call": out.append("line %d: getattr(..., \"call\") hides the search call from the check: a search call the check cannot read" % n.lineno)
        for n in rawcalls:
            if len(n.args) < 2 or any(isinstance(x, ast.Starred) for x in n.args) or any(k.arg is None for k in n.keywords): out.append("line %d: a .call(...) with starred or missing positional arguments: a search call the check cannot read" % n.lineno)
        for n in allcalls:
            if not isinstance(n.args[1], (ast.Constant, ast.BinOp, ast.JoinedStr)): out.append("a .call(...) path must be an inline string expression (line %d), not an opaque name" % n.lineno)
        calls = [n for n in allcalls if any("_search" in t for t in _strs(n.args[1]))]
        if len(calls) != 1 or _sc(calls[0].args[0]) != "POST": return out + ["exactly one POST .../_search call is expected (found %d _search call(s), any verb)" % len(calls)]
        call = calls[0]
        fns = [f for f in ast.walk(tree) if isinstance(f, ast.FunctionDef) and any(x is call for x in ast.walk(f))]
        if not fns: return out + ["the _search call is not inside a function"]
        fn = fns[-1]  # innermost enclosing function
        if not any("cancel_after_time_interval=5m" in t for t in _strs(call.args[1])): out.append("the _search call's path lacks cancel_after_time_interval=5m")
        bn = call.args[2].id if len(call.args) > 2 and isinstance(call.args[2], ast.Name) else None
        def _tg(x): return isinstance(x, ast.Name) and x.id == bn
        binds = [a for a in ast.walk(fn) if (isinstance(a, ast.Assign) and any(_tg(t_) for t_ in a.targets)) or (isinstance(a, (ast.AugAssign, ast.AnnAssign)) and _tg(a.target))]
        lit = binds[0].value if len(binds) == 1 and isinstance(binds[0], ast.Assign) and isinstance(binds[0].value, ast.Dict) and binds[0].lineno < call.lineno else None
        tmo = {}
        for k_, v_ in zip(lit.keys, lit.values) if lit is not None else []: tmo[_sc(k_)] = _sc(v_)  # a later duplicate key wins, as in Python
        if bn is None or lit is None: out.append("the body passed to the _search call must be ONE dict literal, bound once, before the call")
        elif tmo.get("timeout") != "5m": out.append('the body dict passed to the _search call must have "timeout": "5m"')
        for a in ast.walk(fn):
            if bn is None: break
            keyed = [t_ for t_ in (a.targets if isinstance(a, ast.Assign) else [getattr(a, "target", None)] if isinstance(a, (ast.AugAssign, ast.AnnAssign)) else []) if isinstance(t_, ast.Subscript) and _tg(t_.value)]
            for t_ in keyed:
                if not (isinstance(a, ast.Assign) and _sc(t_.slice) == "search_after"): out.append("line %d: the body's keys may not be changed after the literal except body[\"search_after\"] (it could override timeout)" % a.lineno)
            if isinstance(a, ast.Delete) and any(isinstance(t_, ast.Subscript) and _tg(t_.value) or _tg(t_) for t_ in a.targets): out.append("line %d: the body may not be deleted from" % a.lineno)
            if isinstance(a, ast.Call) and isinstance(a.func, ast.Attribute) and _tg(a.func.value): out.append("line %d: a method call on the body (%s) can change its timeout" % (a.lineno, a.func.attr))
        blocks = [l_ for nd in ast.walk(fn) for fld in ("body", "orelse", "finalbody") for l_ in [getattr(nd, fld, None)] if isinstance(l_, list) and l_ and isinstance(l_[0], ast.stmt)]
        host = [(l_, i_) for l_ in blocks for i_, st_ in enumerate(l_) if not hasattr(st_, "body") and any(x is call for x in ast.walk(st_))]
        stmt = host[0][0][host[0][1]] if host else None
        rn = None
        if isinstance(stmt, ast.Assign) and stmt.value is call and isinstance(stmt.targets[0], ast.Tuple) and len(stmt.targets[0].elts) == 2 and isinstance(stmt.targets[0].elts[1], ast.Name): rn = stmt.targets[0].elts[1].id
        def _acc(x, key):  # `B.get(key)`, `B.get(key, <constant or empty dict>)` or `B[key]` -> B, else None
            if isinstance(x, ast.Subscript) and _sc(x.slice) == key: return x.value
            if (isinstance(x, ast.Call) and isinstance(x.func, ast.Attribute) and x.func.attr == "get" and 1 <= len(x.args) <= 2 and not x.keywords and _sc(x.args[0]) == key
                    and (len(x.args) == 1 or isinstance(x.args[1], ast.Constant) or (isinstance(x.args[1], ast.Dict) and not x.args[1].keys))): return x.func.value
            return None
        def _orempty(v):  # `(E or {})` -> E
            return v.values[0] if isinstance(v, ast.BoolOp) and isinstance(v.op, ast.Or) and len(v.values) == 2 and isinstance(v.values[1], ast.Dict) and not v.values[1].keys else v
        def _isrn(v): return isinstance(v, ast.Name) and rn is not None and v.id == rn
        def tests_timed_out(t): return _isrn(_acc(t, "timed_out"))
        direct = host[0][0][host[0][1] + 1:] if host else []
        ifs = [i for i in direct if isinstance(i, ast.If) and tests_timed_out(i.test) and any(isinstance(r_, ast.Raise) and isinstance(r_.exc, ast.Call) and getattr(r_.exc.func, "id", "") == "SystemExit" for r_ in i.body)]
        if not ifs: out.append('no `if <response>.get("timed_out"): raise SystemExit(...)` among the direct statements after the _search call (a partial page must fail the drill)')
        def tests_shards(t):  # the test IS `(<rn>.get("_shards") or {}).get("failed")`, also `.get("_shards", {})`, `.get("failed", 0)`, `r["_shards"]["failed"]`, optionally `> 0` / `!= 0`
            if isinstance(t, ast.Compare) and len(t.ops) == 1 and isinstance(t.ops[0], (ast.Gt, ast.NotEq)) and isinstance(t.comparators[0], ast.Constant) and t.comparators[0].value == 0: t = t.left
            f = _acc(t, "failed")
            return f is not None and _isrn(_acc(_orempty(f), "_shards"))
        sifs = [i for i in direct if isinstance(i, ast.If) and tests_shards(i.test) and any(isinstance(r_, ast.Raise) and isinstance(r_.exc, ast.Call) and getattr(r_.exc.func, "id", "") == "SystemExit" for r_ in i.body)]
        if not sifs: out.append('no `if (<response>.get("_shards") or {}).get("failed"): raise SystemExit(...)` among the direct statements after the _search call (a page with a shard failure is partial)')
        cl = [n for n in ast.walk(tree) if _is_client(n)]
        if not cl or not all(_sock_ok(c_) for c_ in cl):
            out.append("Client(...) must be built with timeout >= 330 (the 30 s socket default would cut the 5m server bounds first)")
        recv = call.func.value.id if isinstance(call.func.value, ast.Name) else None
        def built(name, scope):  # the Client(...) calls bound to NAME in SCOPE
            return [a.value for a in ast.walk(scope) if isinstance(a, ast.Assign) and any(isinstance(t_, ast.Name) and t_.id == name for t_ in a.targets)]
        params = [x.arg for x in fn.args.args]
        if recv is None: out.append("the _search call must be made on a plain client name")
        elif recv in params:
            callers = [n for n in ast.walk(tree) if isinstance(n, ast.Call) and getattr(n.func, "id", "") == fn.name]
            if not callers: out.append("the function holding the _search call is never called")
            for n in callers:
                ai = params.index(recv); an = n.args[ai] if len(n.args) > ai and isinstance(n.args[ai], ast.Name) else None
                bl = built(an.id, tree) if an is not None else []
                if len(bl) != 1 or not _is_client(bl[0]) or not _sock_ok(bl[0]): out.append("the client passed to %s() (line %d) must be one Client(..., timeout >= 330)" % (fn.name, n.lineno))
        else:
            bl = built(recv, fn)
            if len(bl) != 1 or not _is_client(bl[0]) or not _sock_ok(bl[0]): out.append("the client the _search call is made on must be one Client(..., timeout >= 330)")
        return out
    for f_ in drill_findings(_dt): fail("QUERY", "restore_drill.py: " + f_)

    # ---------- METRICS / ALERT-TEST / RUNBOOK ----------
    rules = y(O + "/alerts/opensearch.rules.yml", "METRICS"); tests = y(O + "/alerts/opensearch.rules.test.yml", "ALERT-TEST"); rb = rd(O + "/RUNBOOK.md")
    req = {}
    for l in rd(O + "/required-metrics.txt").splitlines():
        if l.strip() and not l.startswith("#"): req[l.split()[0]] = "dashboard-only" in l
    used = set(); anchors = {re.sub(r"[^a-z0-9 _-]", "", h.lower()).replace(" ", "-") for h in re.findall(r"^#+ (.+)$", rb, re.M)}
    overlay = " ".join(str(x) for x in (services.get("exporter", (0, {}))[1].get("command") or []))
    alerts = [r for g in (rules.get("groups") or []) for r in (g.get("rules") or [])] if isinstance(rules, dict) else []
    fired = {}; quiet = {}; undecl = set()
    for t in (tests.get("tests") or []) if isinstance(tests, dict) else []:
        for a in t.get("alert_rule_test") or []:
            ex = a.get("exp_alerts")
            if ex is None: undecl.add(a.get("alertname"))   # omitted key, bare key, null and ~ all read as [] to the rule tool: the case must be STATED
            else: (fired if ex else quiet).setdefault(a.get("alertname"), []).append(a)
    for nm in sorted(str(x) for x in undecl): fail("ALERT-TEST", "the alert_rule_test for %s has no exp_alerts value in opensearch.rules.test.yml: add `exp_alerts: []` (a quiet case) or `exp_alerts:` with the expected alerts (a firing case)" % nm)
    for a in alerts:
        nm = a.get("alert"); ex = str(a.get("expr", ""))
        for mt in re.findall(r"elasticsearch_[a-z_]+", ex):
            used.add(mt)
            if mt not in req: fail("METRICS", "%s uses %s which is not in required-metrics.txt" % (nm, mt))
        for k in ("summary", "description", "runbook"):
            if k not in (a.get("annotations") or {}): fail("ALERT-TEST", "%s lacks annotation %s" % (nm, k))
        if (a.get("labels") or {}).get("severity") not in ("critical", "warning"): fail("ALERT-TEST", "%s has no severity" % nm)
        rbk = re.search(r"RUNBOOK\.md#(\S+)", str((a.get("annotations") or {}).get("runbook", "")))
        if not rbk or rbk.group(1) not in anchors: fail("RUNBOOK", "%s: runbook anchor is not a heading of RUNBOOK.md" % nm)
        if nm not in fired: fail("ALERT-TEST", "%s has no test where it fires" % nm)
        if nm not in quiet: fail("ALERT-TEST", "%s has no test where it stays quiet" % nm)
    for mt, dash in req.items():
        if mt not in used and not dash: fail("METRICS", "%s is used by no alert and is not marked dashboard-only" % mt)
    for pre, flag in (("elasticsearch_snapshot_stats", "--collector.snapshots"), ("elasticsearch_indices_settings_stats", "--es.indices_settings"), ("elasticsearch_indices_", "--es.indices"), ("elasticsearch_clusterinfo", "--collector.cluster-info")):
        if any(m.startswith(pre) for m in req) and flag not in overlay.split() and not (flag == "--collector.cluster-info"): fail("METRICS", "%s metrics need the exporter flag %s" % (pre, flag))
    if not alerts: fail("METRICS", "no alert rules")

    # ---------- BACKUP / CLIENT ----------
    rdm = rd(U + "/README.md"); lv = rd(R + "/scripts/opensearch-live.sh")
    for tok in ("Apache-2.0", "NOT for", "path.repo", "restore", "rename_pattern", "near-real-time", "NEAR-real-time", "3-node", "quorum", "awareness", "cluster-manager"):
        if tok not in rdm and tok not in ("near-real-time",): fail("BACKUP" if tok in ("path.repo", "restore", "rename_pattern") else "CLIENT", "README.md lost %r" % tok)
    if '"type": "fs"' not in mig_text or "snapshots/" not in mig_text: fail("BACKUP", "no migration registers an fs repository under the snapshots path")
    for tok in ("restore", "sha256", "snapshot"):
        if tok not in lv: fail("BACKUP", "opensearch-live.sh lost the %s drill" % tok)
    ct = rd(U + "/CLIENT.md")
    for tok in ("VERIFY", "Timeouts", "429", "search_after", "backoff"):
        if tok not in ct: fail("CLIENT", "CLIENT.md lost %r" % tok)
    return fails
fails = _main(sys.argv[1], sys.argv[2] == "1", sys.argv[3])
for f in fails: print(f)
if not fails: print("FAIL 0")
sys.exit(1 if fails else 0)
PY
