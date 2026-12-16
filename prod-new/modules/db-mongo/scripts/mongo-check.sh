#!/usr/bin/env bash
# mongo-check.sh - hermetic static gate for the db-mongo module. No docker, no network, seconds.
#   mongo-check.sh [--root MODULE_DIR] [--manifest]     (MODULE_DIR holds module.json and mongo/)
# One `FAIL <RULE>: ...` line per finding; exit 1 if any, else `FAIL 0`.
# Threat model: a guard against honest drift and plausible mistakes (a dropped secret, a moved line, a decoy left in a heredoc), NOT a sandbox
# against an author who deliberately evades it with shell tricks. A rule about what RUNS reads shell source with comments, heredoc BODIES and line
# continuations removed (a heredoc may still WRITE a file; a statement that sits only inside a body does not count); a compose fact is decided on
# the parsed service structure (quoted or plain names, flow or block lists, short or long syntax), never on exact text. The compose parser is
# hand-written on purpose: PyYAML is in the CI image (the kafka module needs it), but a generated repo is not guaranteed to have it and this
# module's own scripts (repo_units.py) are standard-library only. What it does not follow (`extends:`, `<<:` merge keys, flow lists of
# `{source: ...}` maps) is refused with ONE clear finding rather than misread.
# Rules: MODULE-JSON(only with --manifest) REPO-YAML(only when repo.yaml is at the root) PIN-LOCK PIN-COMPOSE STALE CONF-AUTH CONF-TLS CONF-NOSCRIPT CONF-KEYFILE NO-PORTS
# HEALTHCHECK HARDENING SECRET-ENV SECRET-TREE ROLES-SET ROLES-APP ROLES-MIGRATOR SCHEMA DECLARED-KEYS QUERIES MIGRATION-NAME MIGRATION-LINT PLACEMENT-PREFIX(only with --manifest)
# CLIENT-DEFAULTS UNKNOWN-METRIC ORPHAN-METRIC NO-FIRING-TEST NO-QUIET-TEST ANNOTATION RUNBOOK-ANCHOR
# RUNBOOK-BACKUP EXPORTER-PIN EXPORTER-HARDENING CONF-PROFILER TIME-LIMIT BACKUP README-SETTINGS.
set -uo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
MANIFEST=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --root) [ "$#" -ge 2 ] || { echo "usage: mongo-check.sh [--root MODULE_DIR] [--manifest]" >&2; exit 2; }; R=$(cd "$2" && pwd); shift 2 ;;
    --manifest) MANIFEST=1; shift ;;
    *) echo "usage: mongo-check.sh [--root MODULE_DIR] [--manifest]" >&2; exit 2 ;;
  esac
done
export MONGO_CHECK_MANIFEST=$MANIFEST
exec python3 -I - "$R" <<'PY'
import json, os, re, sys, datetime
R = sys.argv[1]; M = R + "/mongo"; O = M + "/observability"
fails = []
def fail(rule, msg): fails.append("FAIL %s: %s" % (rule, msg))
def rd(p):
    try: return open(p, encoding="utf-8").read()
    except OSError: fail("MISSING", p[len(R)+1:]); return ""
def lock(p):
    d = {}
    for l in rd(p).splitlines():
        if l.strip() and not l.lstrip().startswith("#") and " = " in l:
            k, v = l.split(" = ", 1); d[k.strip()] = v.strip()
    return d
def code(t, c="#"):  # source without full-line and trailing comments: a comment must never satisfy a rule. Quote-aware: a `#` inside "..." / '...' / `...` is text
    out = []
    for l in t.splitlines():
        q = None; k = 0; cut = len(l)
        while k < len(l):
            ch = l[k]
            if q:
                if ch == "\\" and q == '"': k += 1
                elif ch == q: q = None
            elif ch in "\"'`": q = ch
            elif l.startswith(c, k) and (k == 0 or l[k-1].isspace()): cut = k; break
            k += 1
        out.append(l[:cut].rstrip())
    return "\n".join(out)
DIG = re.compile(r"^sha256:[0-9a-f]{64}$")

# MODULE-JSON

# --manifest: module.json at a module root is never placed by the assembler, so the manifest rule belongs to the module tree only.
# The module's own selftest passes --manifest; the shipped Makefile targets (what a generated repo runs) do not.
if os.environ.get("MONGO_CHECK_MANIFEST"):
    try:
        mj = json.loads(rd(R + "/module.json")); u = mj["units"][0]
        if (mj.get("unit_kind"), u.get("kind"), u.get("language"), u.get("path")) != ("database", "database", "mongodb", "mongo"):
            fail("MODULE-JSON", "unit must be database/database/mongodb path mongo")
    except Exception as e: fail("MODULE-JSON", "unreadable: %s" % e)
# An assembled monorepo has repo.yaml at its root: its unit entry must be this unit.
if os.path.isfile(R + "/repo.yaml"):
    sys.dont_write_bytecode = True; sys.path.insert(0, R + "/scripts")
    try: import repo_units
    except Exception as e: repo_units = None; fail("REPO-YAML", "scripts/repo_units.py is missing or unreadable (%s); a repo.yaml cannot be checked without it" % e)
    if repo_units is not None:
        try:
            if not repo_units.registered(rd(R + "/repo.yaml"), {"id": "mongo", "kind": "database", "language": "mongodb", "path": "mongo"}):
                fail("REPO-YAML", "repo.yaml has no unit mongo database/database/mongodb path mongo")
        except repo_units.RepoYamlError as e: fail("REPO-YAML", "repo.yaml refused: %s" % e)

# PIN-LOCK / STALE
il = lock(M + "/image.lock"); ol = lock(O + "/image.lock")
if not re.match(r"^8\.0\.\d+$", il.get("mongo.tag", "")): fail("PIN-LOCK", "mongo.tag must be an exact 8.0.x patch, got %r" % il.get("mongo.tag"))
for lk, name in ((il, "mongo"), (ol, "exporter"), (ol, "prometheus")):
    if not DIG.match(lk.get(name + ".digest", "")): fail("PIN-LOCK", "%s.digest missing or not sha256:<64 hex>" % name)
    if lk.get(name + ".tag", "") in ("", "latest"): fail("PIN-LOCK", "%s.tag missing or latest" % name)
for lk, nm in ((il, "image.lock"), (ol, "observability/image.lock")):
    try:
        age = (datetime.date.today() - datetime.date.fromisoformat(lk["verified_utc"])).days
        if age > 365: fail("STALE", "%s verified_utc is %d days old" % (nm, age))
    except Exception: fail("STALE", "%s has no valid verified_utc" % nm)

compose = rd(M + "/compose.yml"); ov = rd(M + "/compose.observability.yml")
cc = code(compose)
def ind(l): return len(l) - len(l.lstrip(" "))
def services(txt):  # {service name: its comment-stripped lines}: the children of the top-level `services:` key, at whatever indent the file uses
    ls = txt.splitlines(); out = {}; i = 0
    while i < len(ls) and not re.match(r"^services:\s*$", ls[i]): i += 1
    cur = None; si = None
    for l in ls[i+1:]:
        if not l.strip(): continue
        if ind(l) == 0: break
        if si is None: si = ind(l)
        m = re.match(r"^(\s*)[\"']?([\w.-]+)[\"']?:\s*$", l)
        if m and ind(l) == si: cur = m.group(2); out[cur] = []
        elif cur is not None: out[cur].append(l)
    return out
def svc_key(blk, key):  # the lines of `key:` inside a service block (its own value, inline or nested), or None; only the block's own key level counts
    if not blk: return None
    ki = min(ind(l) for l in blk)
    for n, l in enumerate(blk):
        m = re.match(r"^\s*%s:\s*(.*)$" % re.escape(key), l)
        if m and ind(l) == ki:
            body = [m.group(1)] if m.group(1) else []
            for x in blk[n+1:]:
                if ind(x) > ki or x.lstrip().startswith("-"): body.append(x)
                else: break
            return body
    return None
def svc_unfollowed(blk):  # True when the service's secrets are written in a shape this parser does not follow
    body = svc_key(blk, "secrets")
    return bool(body) and "{" in "\n".join(body) and "".join(body).lstrip().startswith("[")
def svc_secrets(blk):  # the secret NAMES a service mounts: `[a, b]` (even over several lines), `- a`, `- 'a'`, `- source: a` (target/mode in any order); None if no secrets key
    body = svc_key(blk, "secrets")
    if body is None: return None
    if svc_unfollowed(blk): return None
    s = "\n".join(body).strip(); names = set()
    if s.startswith("["):
        for x in s.strip("[]").split(","):
            x = x.strip().strip("'\"")
            if x: names.add(x)
        return names
    for it in re.split(r"^\s*-\s*", s, flags=re.M)[1:]:
        m = re.search(r"\bsource:\s*['\"]?([\w.-]+)", it) or re.match(r"['\"]?([\w.-]+)['\"]?\s*$", it.strip().split("\n")[0])
        if m: names.add(m.group(1))
    return names
SERVICES = services(cc)
def declared(txt):  # names under the top-level `secrets:` key
    ls = txt.splitlines(); i = 0
    while i < len(ls) and not re.match(r"^secrets:\s*$", ls[i]): i += 1
    out = set(); si = None
    for l in ls[i+1:]:
        if not l.strip(): continue
        if ind(l) == 0: break
        si = ind(l) if si is None else si
        m = re.match(r"^[\"']?([\w.-]+)[\"']?:", l.strip()) if ind(l) == si else None
        if m: out.add(m.group(1))
    return out
DECLARED = declared(cc)
def shsrc(text):  # shell source a rule may trust to RUN: comments, heredoc bodies and `\\` line continuations removed (a body is text, never a command)
    out = []; delim = []
    for l in code(text).splitlines():
        if delim:
            if (l.lstrip("\t") if delim[0][1] else l).strip() == delim[0][0]: delim.pop(0)
            continue
        out.append(l)
        probe = re.sub(r"\$\(\(.*?\)\)|\(\(.*?\)\)", "", l)
        for m in re.finditer(r"(?<!<)<<(?!<)(-?)\s*\\?(['\"]?)(\w+)\2", probe): delim.append((m.group(3), m.group(1) == "-"))
    return re.sub(r"\\\n\s*", " ", "\n".join(out))
refs = re.findall(r"^\s*image:\s*(\S+)", compose, re.M)
for r in refs:
    if "@" not in r or r.split("@", 1)[1] != il.get("mongo.digest") or r.split("@")[0] != "%s:%s" % (il.get("mongo.image"), il.get("mongo.tag")):
        fail("PIN-COMPOSE", "compose.yml image %s differs from image.lock (tag:digest)" % r)
if not refs: fail("PIN-COMPOSE", "compose.yml has no image")
er = re.findall(r"^\s*image:\s*(\S+)", ov, re.M)
if er != ["%s:%s@%s" % (ol.get("exporter.image"), ol.get("exporter.tag"), ol.get("exporter.digest"))]:
    fail("EXPORTER-PIN", "overlay exporter image must equal observability/image.lock exactly, got %s" % er)

# CONF
conf = rd(M + "/conf/mongod.conf")
if not re.search(r"^\s*authorization:\s*enabled\s*(#.*)?$", conf, re.M): fail("CONF-AUTH", "security.authorization must be enabled")
if not re.search(r"^\s*mode:\s*requireTLS\b", conf, re.M): fail("CONF-TLS", "net.tls.mode must be requireTLS")
if not re.search(r"^\s*javascriptEnabled:\s*false\b", conf, re.M): fail("CONF-NOSCRIPT", "security.javascriptEnabled must be false")
if not re.search(r"^\s*keyFile:\s*\S+", conf, re.M): fail("CONF-KEYFILE", "replica set needs security.keyFile")
pm = re.search(r"^operationProfiling:\s*\n((?:[ \t]+\S.*\n?)+)", conf, re.M)
pb = pm.group(1) if pm else ""
pt = re.search(r"^\s*slowOpThresholdMs:\s*(\d+)\s*(#.*)?$", pb, re.M)
if not re.search(r"^\s*mode:\s*slowOp\s*(#.*)?$", pb, re.M): fail("CONF-PROFILER", "operationProfiling.mode must be slowOp")
if not pt or not 1 <= int(pt.group(1)) <= 100: fail("CONF-PROFILER", "operationProfiling.slowOpThresholdMs must be an integer in 1..100")

# TIME-LIMIT: the server-side default read limit (MongoDB 8.0 defaultMaxTimeMS cluster parameter), applied at bootstrap
lim = code(rd(M + "/bootstrap/15-limits.js"), "//"); initsh = shsrc(rd(M + "/bootstrap/init.sh"))
lm = re.search(r"setClusterParameter:\s*\{\s*defaultMaxTimeMS:\s*\{\s*readOperations:\s*(\d+)\s*\}\s*\}", lim)
if not lm or not 1 <= int(lm.group(1)) <= 300000: fail("TIME-LIMIT", "bootstrap/15-limits.js must set defaultMaxTimeMS readOperations to an integer in 1..300000 ms (0 means no limit)")
if not re.search(r"^\s*mongosh\b[^\n]*--file /bootstrap/15-limits\.js(\s*\|\|[^\n]*)?\s*$", initsh, re.M): fail("TIME-LIMIT", "init.sh does not run bootstrap/15-limits.js with mongosh (outside any heredoc body)")
if "featureCompatibilityVersion" not in lim: fail("TIME-LIMIT", "15-limits.js must detect featureCompatibilityVersion < 8.0 and skip with a message instead of aborting bootstrap")

# COMPOSE hardening
if re.search(r"^\s*ports:", compose + ov, re.M): fail("NO-PORTS", "no service may publish a port")
hc = svc_key(svc_key(SERVICES.get("mongo"), "healthcheck"), "test")
if not hc or "isWritablePrimary" not in "\n".join(hc): fail("HEALTHCHECK", "the mongo service needs a healthcheck whose test uses isWritablePrimary (ping passes before rs.initiate)")
for nm, txt, n in (("compose.yml", compose, 2), ("compose.observability.yml", ov, 1)):
    for k, pat in (("cap_drop", r"cap_drop:\s*\[ALL\]"), ("read_only", r"read_only:\s*true"), ("no-new-privileges", r"no-new-privileges:true")):
        if len(re.findall(pat, txt)) < n: fail("HARDENING", "%s: every service needs %s" % (nm, k))
    if len(re.findall(r"^\s*cpus:", txt, re.M)) < n or len(re.findall(r"^\s*mem_limit:", txt, re.M)) < n: fail("HARDENING", "%s: cpus and mem_limit on every service" % nm)
if "user:" not in ov: fail("EXPORTER-HARDENING", "exporter must run as a non-root user")

# SECRETS
for nm, txt in (("compose.yml", compose), ("compose.observability.yml", ov)):
    for l in txt.splitlines():
        if re.search(r"(PASSWORD|PASSWD|SECRET|TOKEN)\w*\s*[:=]\s*\S", l) and "_FILE" not in l and not l.strip().startswith("mongo_") and "file:" not in l and not l.strip().startswith("#"):
            fail("SECRET-ENV", "%s: inline secret-like variable: %s" % (nm, l.strip()[:60]))
for dp, dn, fn in os.walk(R):
    for f in fn:
        p = os.path.join(dp, f)
        if "/scripts/tests/" in p or f.endswith(".example"): continue
        try: t = open(p, encoding="utf-8").read()
        except Exception: continue
        if re.search(r"-----BEGIN [A-Z ]*PRIVATE KEY-----", t) or re.search(r"mongodb(\+srv)?://[^/\s:@$<]+:[^@\s$<]{3,}@", t):
            fail("SECRET-TREE", "secret material in %s" % p[len(R)+1:])

# ROLES
roles = rd(M + "/bootstrap/10-roles.js")
for u in ("app", "readonly", "migrator", "monitor", "backup"):
    if not re.search(r'\["%s",' % u, roles): fail("ROLES-SET", "user %s not created" % u)
m = re.search(r"appRW:\s*\[(.*?)\]\s*\}\s*\]", roles, re.S)
if not m: fail("ROLES-APP", "appRW role not found")
else:
    acts = set(re.findall(r'"(\w+)"', m.group(1))) - {"resource"}
    extra = acts - {"find", "insert", "update", "remove"}
    if extra: fail("ROLES-APP", "appRW actions are an ALLOWLIST (find, insert, update, remove); extra: %s" % ",".join(sorted(extra)))
GRANTS = {"app": {("appRW", "admin")}, "readonly": {("read", "APPDB")}, "migrator": {("migratorRole", "admin")}, "monitor": {("clusterMonitor", "admin"), ("read", "local")}, "backup": {("backup", "admin"), ("backupNoLimit", "admin")}}
found = {}
for u, body in re.findall(r'\["(\w+)",\s*secret\("/run/secrets/mongo_\w+_password"\),\s*\[(.*?)\]\],', roles, re.S):
    found[u] = set(re.findall(r'role:\s*"(\w+)",\s*db:\s*(?:"(\w+)"|(\w+))', body))
    found[u] = set((r, d or d2) for r, d, d2 in found[u])
for u, want in GRANTS.items():
    if u not in found: fail("ROLES-APP", "user %s is not parseable in the exact allowlisted shape (fail closed)" % u)
    elif found[u] != want: fail("ROLES-APP", "user %s grants %s; the allowlist is %s" % (u, sorted(found[u]), sorted(want)))
SHAPES = ["admin.createRole({ role: name, privileges, roles: [] })", "admin.updateRole(name, { privileges, roles: [] })",
          "admin.createUser({ user, pwd, roles: grants })", "admin.updateUser(user, { pwd, roles: grants })"]
CALLS = re.compile(r"\b(createUser|updateUser|grantRolesToUser|createRole|updateRole|grantRolesToRole|grantPrivilegesToRole|grantPrivilegesToUser)\s*\(")
left = roles
for sh in SHAPES:
    if left.count(sh) != 1: fail("ROLES-APP", "10-roles.js must contain exactly once: %s" % sh)
    left = left.replace(sh, "")
if CALLS.search(left): fail("ROLES-APP", "10-roles.js has a user/role call outside the allowlisted shapes")
ini = rd(M + "/bootstrap/init.sh")
if CALLS.search(ini): fail("ROLES-APP", "init.sh has a user/role call: the root bootstrap lives in 05-root.js")
root05 = rd(M + "/bootstrap/05-root.js").replace('a.createUser({user: "root", pwd: rootPw, roles: ["root"]})', "")
if CALLS.search(root05): fail("ROLES-APP", "05-root.js has a user/role call besides the root bootstrap")
if "dropDatabase" in roles or re.search(r'role:\s*"(dbOwner|dbAdmin)"', roles): fail("ROLES-MIGRATOR", "migrator must not hold dropDatabase / dbOwner / dbAdmin")
if "collMod" not in roles or "createIndex" not in roles: fail("ROLES-MIGRATOR", "migrator must hold createIndex and collMod")

# SCHEMA / INDEX / QUERIES
ALLOWED = {"bsonType", "required", "properties", "additionalProperties", "description", "enum", "minimum", "maximum", "minLength", "maxLength", "pattern", "items", "minItems", "maxItems", "uniqueItems", "title", "multipleOf", "exclusiveMinimum", "exclusiveMaximum", "allOf", "anyOf", "oneOf", "not", "minProperties", "maxProperties", "patternProperties", "dependencies", "additionalItems"}
def walk(n, path):
    if isinstance(n, dict):
        for k, v in n.items():
            if path.endswith("properties") and not path.endswith("additionalProperties"): walk(v, path + "." + k); continue
            if k not in ALLOWED: fail("SCHEMA", "unsupported $jsonSchema keyword %r at %s" % (k, path))
            walk(v, path + "." + k)
    elif isinstance(n, list):
        for i in n: walk(i, path)
schemas = sorted(f for f in os.listdir(M + "/schemas") if f.endswith(".json")) if os.path.isdir(M + "/schemas") else []
if not schemas: fail("SCHEMA", "no schemas/*.json")
cols = set()
for f in schemas:
    try: s = json.loads(rd(M + "/schemas/" + f)); js = s["validator"]["$jsonSchema"]; cols.add(s["collection"])
    except Exception as e: fail("SCHEMA", "%s unreadable: %s" % (f, e)); continue
    # DECLARED-KEYS: bootstrap/migrate.js hands these files to a migration as DECLARED, and the migration lint lets a DECLARED member stand where it refuses a literal (options, keys, names): so the
    # files may carry ONLY what the lint accepts in a literal. No expireAfterSeconds / viewOn / pipeline / capped / timeseries / clusteredIndex / unknown option, and nothing but $jsonSchema in the validator
    # ($where, $function and $expr are server-side code: the $jsonSchema keyword list below already refuses them inside it)
    if set(s) - {"collection", "validationLevel", "validationAction", "validator"}: fail("DECLARED-KEYS", "%s: unknown top-level key(s) %s (expireAfterSeconds, viewOn, pipeline, capped, timeseries, clusteredIndex and any other collection option are not something a migration may create)" % (f, sorted(set(s) - {"collection", "validationLevel", "validationAction", "validator"})))
    if set(s["validator"]) - {"$jsonSchema"}: fail("DECLARED-KEYS", "%s: the validator carries %s beside $jsonSchema ($where, $function and $expr run code on the server)" % (f, sorted(set(s["validator"]) - {"$jsonSchema"})))
    if js.get("bsonType") != "object" or not js.get("required") or js.get("additionalProperties") is not False: fail("SCHEMA", "%s: top level needs bsonType object, required, additionalProperties:false" % f)
    if (s.get("validationLevel"), s.get("validationAction")) != ("strict", "error"): fail("SCHEMA", "%s: validationLevel strict and validationAction error" % f)
    for k, v in js.get("properties", {}).items():
        if isinstance(v, dict) and v.get("bsonType") == "object" and v.get("additionalProperties") is not False: fail("SCHEMA", "%s: nested object %s needs additionalProperties:false" % (f, k))
    walk(js, "$jsonSchema")
idx = {}
for f in sorted(os.listdir(M + "/indexes")) if os.path.isdir(M + "/indexes") else []:
    for i in json.loads(rd(M + "/indexes/" + f)):
        if set(i) - {"collection", "name", "key", "unique", "sparse", "partialFilterExpression", "hidden"}: fail("DECLARED-KEYS", "%s: index %s carries unknown key(s) %s (expireAfterSeconds makes a TTL index that DELETES documents; collation, weights, ... are not read by a migration)" % (f, i.get("name"), sorted(set(i) - {"collection", "name", "key", "unique", "sparse", "partialFilterExpression", "hidden"})))
        for o in idx.get(i["collection"], []):
            if o["name"] == i["name"] or o["key"] == i["key"]: fail("QUERIES", "duplicate index name or key: %s" % i["name"])
        idx.setdefault(i["collection"], []).append(i)
for f in sorted(os.listdir(M + "/queries")) if os.path.isdir(M + "/queries") else []:
    q = json.loads(rd(M + "/queries/" + f))
    if not isinstance(q.get("maxExaminedPerReturned"), int) or q["maxExaminedPerReturned"] > 50: fail("QUERIES", "%s: maxExaminedPerReturned must be an int <= 50" % f)
    if not q.get("queries"): fail("QUERIES", "%s: needs at least one query" % f)
    qn = [x.get("name") for x in q.get("queries", [])]
    if len(qn) != len(set(qn)): fail("QUERIES", "%s: duplicate query names" % f)
    for x in q.get("queries", []):
        if x.get("collection") not in cols: fail("QUERIES", "%s: query %s names an undeclared collection" % (f, x.get("name")))
        elif len(idx.get(x["collection"], [])) < 2: fail("QUERIES", "%s: collection %s needs declared indexes" % (f, x["collection"]))
eg = rd(M + "/gates/explain-check.js")
for tok in ("COLLSCAN", '"SORT"', "totalDocsExamined"):
    if tok not in eg: fail("QUERIES", "gates/explain-check.js lost its %s check" % tok)
mig = sorted(os.listdir(M + "/migrations")) if os.path.isdir(M + "/migrations") else []
js = [f for f in mig if f.endswith(".js")]
if not js: fail("MIGRATION-NAME", "no migrations")
for i, f in enumerate(js):
    if not re.match(r"^\d{4}_[a-z0-9_]+\.js$", f) or int(f[:4]) != i + 1: fail("MIGRATION-NAME", "%s: expected NNNN_snake.js numbered 0001.." % f)

# PLACEMENT-PREFIX (module tree only; an assembled repo's scripts/tests holds other modules' trees): every directory this module places under scripts/tests starts with mongo-
if os.environ.get("MONGO_CHECK_MANIFEST") and os.path.isdir(R + "/scripts/tests"):
    for d_ in sorted(os.listdir(R + "/scripts/tests")):
        if os.path.isdir(R + "/scripts/tests/" + d_) and not d_.startswith("mongo-"):
            fail("PLACEMENT-PREFIX", "scripts/tests/%s is placed by this module but does not start with mongo-: another database module may place the same path (the assembler refuses two modules placing one file)" % d_)
# MIGRATION-LINT: the migration scripts pass scripts/mongo_migration_lint.py (tokenised; rules in its header), with the declared indexes as the drop-index reference
import subprocess
lint = R + "/scripts/mongo_migration_lint.py"
if not os.path.isfile(lint): fail("MIGRATION-LINT", "scripts/mongo_migration_lint.py is missing")
else:
    decl = [a_ for f_ in sorted(os.listdir(M + "/indexes")) if f_.endswith(".json") for a_ in ("--declared", M + "/indexes/" + f_)] if os.path.isdir(M + "/indexes") else []
    r_ = subprocess.run(["python3", "-B", "-I", lint] + decl + [M + "/migrations"], capture_output=True, text=True)
    if r_.returncode == 2: fail("MIGRATION-LINT", "the lint could not run: %s" % (r_.stderr.strip() or r_.stdout.strip())[:200])
    for l_ in r_.stdout.splitlines():
        if l_.startswith("FAIL "): fail("MIGRATION-LINT", l_[5:].replace(R + "/", ""))
    if r_.returncode == 1 and not any(l_.startswith("FAIL ") for l_ in r_.stdout.splitlines()): fail("MIGRATION-LINT", "the lint exited 1 without a finding")

# CLIENT
cl = rd(M + "/CLIENT.md")
um = re.search(r"mongodb://\S+", cl)
pairs = [kv.split("=", 1) for kv in um.group(0).split("?", 1)[1].split("&") if "=" in kv] if um and "?" in um.group(0) else []
keys = [k.lower() for k, _ in pairs]
for k in set(keys):
    if keys.count(k) > 1: fail("CLIENT-DEFAULTS", "duplicate URI key %s" % k)
q = {k.lower(): v for k, v in pairs}
for k, v in (("w", "majority"), ("readconcernlevel", "majority")):
    if q.get(k) != v: fail("CLIENT-DEFAULTS", "the documented URI must carry %s=%s" % (k, v))
if "wtimeoutms" in q or not q.get("timeoutms", "").isdigit() or int(q["timeoutms"]) <= 0: fail("CLIENT-DEFAULTS", "the documented URI needs timeoutMS > 0 and no wtimeoutMS")
if "serverselectiontimeoutms" not in q: fail("CLIENT-DEFAULTS", "the documented URI needs serverSelectionTimeoutMS")

# BACKUP: least-privilege user, an on-demand service, a script that dumps with the oplog and only then writes the freshness metric
bk = shsrc(rd(M + "/bootstrap/backup.sh")); rcode = code(roles, "//")
dm = re.search(r"^\s*mongodump\b", bk, re.M)
if not dm or not re.search(r"^\s*mongodump\b[^\n]*(\\\n[^\n]*)*--oplog", bk, re.M): fail("BACKUP", "bootstrap/backup.sh must run mongodump --oplog")
if re.search(r"(^|\s)(-p|--password)[\s=]", bk) or "--config" not in bk: fail("BACKUP", "backup.sh must pass the password through --config, never argv")
sm = re.search(r"^[^\n]*printf[^\n]*mongo_backup_last_success_timestamp_seconds", bk, re.M)
if not dm or not sm or sm.start() < dm.start(): fail("BACKUP", "backup.sh must write mongo_backup_last_success_timestamp_seconds in a printf AFTER the mongodump command")
if not re.search(r"chmod 0644[^\n]*backup_last_success", bk): fail("BACKUP", "backup.sh must chmod 0644 the stamp (umask 077 would hide it from the collector)")
if not re.search(r"backupNoLimit:\s*\[\{\s*resource:\s*\{\s*cluster:\s*true\s*\},\s*actions:\s*\[\"bypassDefaultMaxTimeMS\"\]\s*\}\]", rcode): fail("BACKUP", "10-roles.js needs role backupNoLimit with exactly the bypassDefaultMaxTimeMS action (mongodump cannot pass maxTimeMS)")
if re.search(r"^\s*(extends:|<<:)", cc, re.M): fail("BACKUP", "the check does not follow `extends:` or `<<:` merge keys in compose.yml: write each service's secrets as a plain list")
for sn, sbk in SERVICES.items():  # a mongo_ secret a service mounts must be declared at the top level
    und = sorted(x for x in (svc_secrets(sbk) or set()) if x.startswith("mongo_") and x not in DECLARED)
    if und: fail("BACKUP", "service %s mounts mongo_ secrets that compose.yml does not declare under its top-level secrets: %s" % (sn, und))
sb = SERVICES.get("mongo-backup")
if not sb: fail("BACKUP", "compose.yml needs the mongo-backup service")
else:
    if svc_unfollowed(sb): fail("BACKUP", "the check does not follow a flow list of {source: ...} maps in mongo-backup: write the service's secrets as a plain list")
    have = svc_secrets(sb) or set()
    # least privilege: of the mongo_* secrets this file DECLARES, the backup service may mount only the CA and its own password; non-mongo_ secrets are unrelated
    forbidden = sorted(x for x in have if x in DECLARED and x.startswith("mongo_") and x not in ("mongo_ca", "mongo_backup_password"))
    if svc_unfollowed(sb): pass
    elif not {"mongo_ca", "mongo_backup_password"} <= have: fail("BACKUP", "mongo-backup must mount mongo_ca and mongo_backup_password; got %s" % sorted(have))
    if forbidden and not svc_unfollowed(sb): fail("BACKUP", "mongo-backup may mount only mongo_ca and mongo_backup_password of the declared mongo_ secrets; it also mounts %s" % forbidden)
    if not re.search(r"^\s*profiles:\s*\[\s*[\"']backup[\"']\s*\]", "\n".join(sb), re.M) and not re.search(r"^\s*profiles:\s*$\n\s*-\s*[\"']?backup[\"']?\s*$", "\n".join(sb), re.M): fail("BACKUP", "mongo-backup must sit in profile backup (on demand)")
if not re.search(r"^\s*mongo_backup_password:\s*\{", cc, re.M): fail("BACKUP", "compose.yml has no top-level mongo_backup_password secret")
# the init service (the one whose entrypoint runs bootstrap/init.sh) and init.sh must agree on secrets, BY NAME, both ways:
# every secret init.sh reads is mounted, every secret mounted is read, and every password it reads reaches the role script through the environment
ic = shsrc(rd(M + "/bootstrap/init.sh"))
ic = "\n".join(l for l in ic.splitlines() if not re.match(r"^\s*(echo|printf)\b", l))
need = set(re.findall(r"(?:\$S|\$\{S\}|/run/secrets)/(mongo_\w+)", ic + "\n" + "\n".join(code(rd(os.path.join(M, "bootstrap", f)), "//") for f in sorted(os.listdir(M + "/bootstrap")) if f.endswith(".js"))))
isv = [b for b in SERVICES.values() if any("/bootstrap/init.sh" in l for l in b)]
if not need or len(isv) != 1: fail("BACKUP", "compose.yml must have exactly one service running bootstrap/init.sh, and init.sh must read secrets")
else:
    if svc_unfollowed(isv[0]): fail("BACKUP", "the check does not follow a flow list of {source: ...} maps in the init service: write the service's secrets as a plain list")
    ihave = svc_secrets(isv[0]) or set()
    if svc_unfollowed(isv[0]): pass
    elif need - ihave: fail("BACKUP", "the init service lacks secrets that init.sh reads: %s" % sorted(need - ihave))
    if ihave - need and not svc_unfollowed(isv[0]): fail("BACKUP", "the init service mounts secrets that init.sh never reads (a dropped read?): %s" % sorted(ihave - need))
    # No password in an argv or an environment (db-mongo, FLX deferred D3): init.sh reads no password and exports none; every password secret the init service
    # mounts is read by a bootstrap script as secret("/run/secrets/<name>") (a file read inside mongosh), and no script reads a password from process.env.
    # mongosh: https://www.mongodb.com/docs/mongodb-shell/write-scripts/ (require of built-ins); the file is the secret the compose service mounts.
    bjs = {f: code(rd(os.path.join(M, "bootstrap", f)), "//") for f in sorted(os.listdir(M + "/bootstrap")) if f.endswith(".js")}
    alljs = "\n".join(bjs.values())
    if re.search(r"(?:^\s*|[;&|]\s*)export\b[^\n]*_PW\b|\b\w+_PW=|\$\{?\w*PW\b|\bpwd?=", ic, re.M) or re.search(r"process\.env\.\w*(?:_PW|PASS\w*)\b", alljs): fail("BACKUP", "a bootstrap password travels in the environment or an argument (init.sh export/VAR_PW=, or process.env.*_PW in a script): read it with secret(\"/run/secrets/<name>\") inside the script")
    jread = set(re.findall(r"secret\(\"/run/secrets/(mongo_\w+)\"\)", alljs))
    loose = sorted(x for x in need if x != "mongo_ca" and x not in jread)
    if loose: fail("BACKUP", "init service mounts a password no bootstrap script reads through secret(\"/run/secrets/<name>\"): %s" % loose)
    live = os.path.join(R, "scripts", "mongo-live.sh")
    if os.path.exists(live):
        lv = code(rd(live), "#")
        if re.search(r"""-p\s+["']?\$\{?\w*PW\b|-e\s+\w*PW=|\bPW=["'$]""", lv): fail("BACKUP", "mongo-live.sh puts a password on a command line or in an environment (-p \"$PW\" / -e PW=): write it to a 0600 file from stdin (putpw/mkcfg)")
    pwneed = {x for x in (ihave if not svc_unfollowed(isv[0]) else set()) if x != "mongo_ca"}
    if pwneed - jread: fail("BACKUP", "the init service mounts secrets that init.sh never reads (a dropped read?): %s" % sorted(pwneed - jread))
tl = shsrc(rd(M + "/bootstrap/tls-init.sh"))
loops = [m for m in re.finditer(r"^\s*for\s+(\w+)\s+in\s+([^;\n]*?)\s*(?:;|\n)\s*do\b(.*?)\bdone\b", tl, re.M | re.S)]
if not any(re.search(r"\bbackup\b", m.group(2)) and re.search(r"mongo_(?:\$\{%s\}[\"']?|\$%s[\"'])_password" % (m.group(1), m.group(1)), m.group(3)) for m in loops): fail("BACKUP", "tls-init.sh must create the backup password: a `for <var> in ... backup ...` loop (outside any heredoc body) whose body writes mongo_${<var>}_password")

# ALERTS / PARITY
rules = rd(O + "/alerts/mongo.rules.yml"); tests = rd(O + "/alerts/mongo.rules.test.yml"); rb = rd(O + "/RUNBOOK.md")
req = {}
for l in rd(O + "/required-metrics.txt").splitlines():
    if l.strip() and not l.lstrip().startswith("#"):
        nm = l.split("#")[0].split()[0]; req[nm] = "dashboard-only" in l
ext = set(l.split("#")[0].split()[0] for l in rd(O + "/external-metrics.txt").splitlines() if l.strip() and not l.lstrip().startswith("#"))
blocks = re.split(r"^\s*-\s*alert:\s*", rules, flags=re.M)[1:]
anchors = set(re.sub(r"[^a-z0-9 -]", "", h.strip().lower()).replace(" ", "-") for h in re.findall(r"^#+\s+(.*)$", rb, re.M))
used = set(); names = []
for b in blocks:
    name = b.split()[0]; names.append(name)
    ex = re.findall(r"^\s*expr:\s*(.*)$", b, re.M)
    if len(ex) != 1 or ex[0].strip() in ("", "|", ">"): fail("UNKNOWN-METRIC", "%s: expr must be one line" % name); continue
    for mt in re.findall(r"\bmongo(?:db)?_[A-Za-z0-9_]+", ex[0]):
        used.add(mt)
        if mt not in req and mt not in ext: fail("UNKNOWN-METRIC", "%s uses %s which is in neither required-metrics.txt nor external-metrics.txt" % (name, mt))
    for a in ("severity", "summary", "description", "runbook"):
        if not re.search(r"^\s*%s:\s*\S" % a, b, re.M): fail("ANNOTATION", "%s lacks %s" % (name, a))
    rbk = re.search(r"runbook:\s*\"?[^\"#\s]*#([a-z0-9-]+)", b)
    if not rbk or rbk.group(1) not in anchors: fail("RUNBOOK-ANCHOR", "%s: runbook anchor not a heading of RUNBOOK.md" % name)
for mt, dash in req.items():
    if mt not in used and not dash: fail("ORPHAN-METRIC", "%s is used by no alert and is not marked dashboard-only" % mt)
for mt in sorted(ext - used): fail("ORPHAN-METRIC", "%s (external-metrics.txt) is used by no alert" % mt)
# a strict YAML subset (block maps, block lists, flow lists/maps, scalars); anything else raises (same parser as db-sqlserver)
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
for an_ in sorted({an_ for an_, st_ in ac_ if st_ == "undecl"}): fail("NO-QUIET-TEST", "the alert_rule_test for %s has no exp_alerts value in mongo.rules.test.yml (omitted, bare, null and ~ all read as []): add `exp_alerts: []` (a quiet case) or `exp_alerts:` with the expected alerts (a firing case)" % an_)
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
                if c_.get("alertname") not in sev_: fail("ANNOTATION", "exp_alerts names an alert with no rule: %s" % c_.get("alertname")); continue
                got_ = (e_.get("exp_labels") or {}).get("severity") if isinstance(e_, dict) and isinstance(e_.get("exp_labels") or {}, dict) else None
                if got_ != sev_.get(c_.get("alertname")): fail("ANNOTATION", "%s: a firing exp_alerts entry does not carry the rule's severity in exp_labels (%r, the rule says %r)" % (c_.get("alertname"), got_, sev_.get(c_.get("alertname"))))
except (YErr, AttributeError, TypeError) as e_: fail("ANNOTATION", "mongo.rules(.test).yml is outside the supported YAML subset or malformed: %s" % e_)
for n in names:
    if not any(a == n and not q for a, q in cases): fail("NO-FIRING-TEST", "%s has no test where it fires" % n)
    if not any(a == n and q for a, q in cases): fail("NO-QUIET-TEST", "%s has no test where it stays quiet" % n)

# RUNBOOK
if not re.search(r"mongodump[^\n]*--oplog", rb) or "mongorestore" not in rb: fail("RUNBOOK-BACKUP", "RUNBOOK.md must document mongodump --oplog and mongorestore")

rm = rd(M + "/README.md")
for tok in ("defaultMaxTimeMS", "system.profile", "slowOpThresholdMs", "mongo_backup_last_success_timestamp_seconds"):
    if tok not in rm: fail("README-SETTINGS", "README.md settings table lost %s" % tok)
if "system.profile" not in rb: fail("README-SETTINGS", "RUNBOOK.md must say which role reads system.profile")

print("\n".join(fails)); print("FAIL %d" % len(fails)); sys.exit(1 if fails else 0)
PY
