#!/usr/bin/env bash
# cache-memcached-check.sh - hermetic static gate for the cache-memcached unit. No docker, no network, seconds.
#
#   cache-memcached-check.sh [ROOT]     ROOT = the directory holding memcached/ and scripts/ (default: this repo)
#   MC_TODAY=YYYY-MM-DD                 override "today" (the selftest uses it for the staleness rule)
#
# Needs python3 with PyYAML (the ps-ci image has both). Each finding is one `FAIL <RULE>: ...` line; exit 1 if any.
# Rules: FILE PIN-IMAGE PIN-PLATFORM PIN-TAG LOCK-STALE FLAG-MISSING FLAG-FORBIDDEN FLAG-VALUE SAME-FLAGS TLS-ENABLE
#        TLS-VERIFY TLS-MINVERSION TLS-FILES TLS-USER TLS-KEYMODE PORTS HARDEN NETWORK MEMLIMIT EXPORTER-PIN EXPORTER-HARDEN EXPORTER-SLAB
#        EXPORTER-TLS SECRET-FILE SECRET-PEM GITIGNORE RING README CLIENT-DOC UNKNOWN-METRIC ORPHAN-METRIC NO-FIRING-TEST
#        NO-QUIET-TEST ANNOTATION RUNBOOK-ANCHOR TEST-ORPHAN
set -euo pipefail
root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
exec python3 -I - "$root" <<'PY'
import datetime, json, os, re, sys
import yaml

root = sys.argv[1]
unit = os.path.join(root, "memcached")
fails = []


def fail(rule, msg):
    fails.append(f"FAIL {rule}: {msg}")


def load(path):
    try:
        with open(path) as f:
            return yaml.load(f, Loader=getattr(yaml, "CSafeLoader", yaml.SafeLoader)) or {}
    except Exception as e:  # noqa: BLE001
        fail("FILE", f"{os.path.relpath(path, root)} unreadable: {type(e).__name__}")
        return {}


def lock(path):
    d = {}
    try:
        for line in open(path):
            line = line.split("#", 1)[0].strip()
            if "=" in line:
                k, v = line.split("=", 1)
                d[k.strip()] = v.strip()
    except OSError:
        fail("FILE", f"{os.path.relpath(path, root)} missing")
    return d


# ---------- pins ----------
il = lock(os.path.join(unit, "image.lock"))
ol = lock(os.path.join(unit, "observability", "image.lock"))
today = datetime.date.fromisoformat(os.environ.get("MC_TODAY") or datetime.date.today().isoformat())
for name, lk in (("image.lock", il), ("observability/image.lock", ol)):
    try:
        age = (today - datetime.date.fromisoformat(lk["verified_utc"])).days
        if age > 365:
            fail("LOCK-STALE", f"{name} verified {age} days ago (> 365)")
    except (KeyError, ValueError):
        fail("LOCK-STALE", f"{name} has no valid verified_utc")
ref = f'{il.get("memcached.image")}:{il.get("memcached.tag")}@{il.get("memcached.digest")}'
eref = f'{ol.get("exporter.image")}:{ol.get("exporter.tag")}@{ol.get("exporter.digest")}'
if il.get("memcached.tag", "latest") == "latest" or not re.fullmatch(r"sha256:[0-9a-f]{64}", il.get("memcached.digest", "")):
    fail("PIN-TAG", "image.lock needs a non-latest tag and a sha256 digest")
if il.get("memcached.digest") in (il.get("memcached.digest.linux/amd64"), il.get("memcached.digest.linux/arm64")):
    fail("PIN-PLATFORM", "image.lock pins a per-platform digest, not the INDEX digest")
if il.get("memcached.tag") != il.get("memcached.version", "?") + "-alpine":
    fail("PIN-TAG", "memcached.tag must be <memcached.version>-alpine")

# ---------- compose: flags ----------
files = {n: load(os.path.join(unit, n)) for n in ("compose.yml", "compose.tls.yml")}
ex_files = {n: load(os.path.join(unit, n)) for n in ("compose.observability.yml", "compose.observability.tls.yml")}
VALUE_FLAGS = ("-U", "-B", "-l", "-p", "-m", "-c", "-t", "-I", "-R", "-b", "-s", "-a", "-Y", "-e")


def parse(cmd):
    d = {"o": {}, "bare": set()}
    i = 0
    while i < len(cmd):
        a = str(cmd[i])
        if a == "-o":
            i += 1
            for kv in str(cmd[i]).split(",") if i < len(cmd) else []:
                k, _, v = kv.partition("=")
                d["o"][k] = v
        elif a in VALUE_FLAGS:
            i += 1
            d[a] = str(cmd[i]) if i < len(cmd) else None
        else:
            d["bare"].add(a)
        i += 1
    return d


flags = {}
for n, doc in files.items():
    svc = (doc.get("services") or {}).get("memcached") or {}
    if svc.get("image") != ref:
        fail("PIN-IMAGE", f"{n}: image {svc.get('image')!r} is not the image.lock reference {ref!r}")
    fl = flags[n] = parse(svc.get("command") or [])
    for need in ("-U", "-B", "-m", "-c", "-t", "-I", "-l"):
        if need not in fl:
            fail("FLAG-MISSING", f"{n}: {need} is not set")
    if "-U" in fl and fl["-U"] != "0":
        fail("FLAG-VALUE", f"{n}: -U must be 0 (UDP off)")
    if "-B" in fl and fl["-B"] != "ascii":
        fail("FLAG-VALUE", f"{n}: -B must be ascii (binary protocol refused)")
    for bad in ("-A", "-v", "-vv", "-vvv", "-S"):
        if bad in fl["bare"]:
            fail("FLAG-FORBIDDEN", f"{n}: {bad} must not be set")
    for bad in ("-Y", "-s"):
        if bad in fl:
            fail("FLAG-FORBIDDEN", f"{n}: {bad} must not be set (clear-text auth file / unix socket)")
    for k in ("-m", "-c", "-t"):
        if k in fl and not str(fl[k]).isdigit():
            fail("FLAG-VALUE", f"{n}: {k} must be a number")
    for p in svc.get("ports") or []:
        if not str(p).startswith("127.0.0.1:"):
            fail("PORTS", f"{n}: published port {p!r} is not bound to 127.0.0.1")
    if n == "compose.yml":
        if svc.get("read_only") is not True:
            fail("HARDEN", "compose.yml: read_only must be true")
        if svc.get("cap_drop") != ["ALL"]:
            fail("HARDEN", "compose.yml: cap_drop must be [ALL]")
        if "no-new-privileges:true" not in (svc.get("security_opt") or []):
            fail("HARDEN", "compose.yml: security_opt no-new-privileges:true missing")
        if str(svc.get("user", "")).split(":")[0] != str(il.get("memcached.uid")):
            fail("HARDEN", f"compose.yml: user must be the image uid {il.get('memcached.uid')}")
        if not svc.get("pids_limit"):
            fail("HARDEN", "compose.yml: pids_limit missing")
        if svc.get("privileged"):
            fail("HARDEN", "compose.yml: privileged")
        if svc.get("volumes"):
            fail("HARDEN", "compose.yml: memcached is not durable, it must have no volumes")
        m = re.fullmatch(r"(\d+)([mg])", str(svc.get("mem_limit", "")))
        need = int(fl["-m"]) * 1.25 + 64 if str(fl.get("-m", "")).isdigit() else 0
        have = int(m.group(1)) * (1024 if m.group(2) == "g" else 1) if m else 0
        if have < need:
            fail("MEMLIMIT", f"compose.yml: mem_limit {svc.get('mem_limit')!r} is below -m x 1.25 + 64 = {need:.0f}m")
        if ((doc.get("networks") or {}).get("mc") or {}).get("internal") is not True:
            fail("NETWORK", "compose.yml: network mc must be internal: true")

a, b = flags.get("compose.yml", {}), flags.get("compose.tls.yml", {})
for k in ("-U", "-B", "-l", "-p", "-m", "-c", "-t", "-I"):
    if a.get(k) != b.get(k):
        fail("SAME-FLAGS", f"{k} differs between compose.yml ({a.get(k)}) and compose.tls.yml ({b.get(k)})")

# ---------- TLS (prod overlay) ----------
if "-Z" not in b.get("bare", set()):
    fail("TLS-ENABLE", "compose.tls.yml: -Z is not set (TLS must be required in the prod overlay)")
o = b.get("o", {})
if o.get("ssl_verify_mode") != "2":
    fail("TLS-VERIFY", "compose.tls.yml: ssl_verify_mode must be 2 (client certificate required)")
if o.get("ssl_min_version") not in ("2", "3"):
    fail("TLS-MINVERSION", "compose.tls.yml: ssl_min_version must be 2 (tlsv1.2) or 3 (tlsv1.3); it takes a number")
for k in ("ssl_chain_cert", "ssl_key", "ssl_ca_cert"):
    if not o.get(k, "").startswith("/run/secrets/"):
        fail("TLS-FILES", f"compose.tls.yml: {k} must point under /run/secrets/")

# ---------- exporter ----------
ov = (ex_files["compose.observability.yml"].get("services") or {}).get("exporter") or {}
if ov.get("image") != eref:
    fail("EXPORTER-PIN", f"exporter image {ov.get('image')!r} is not the observability/image.lock reference")
if ov.get("read_only") is not True or ov.get("cap_drop") != ["ALL"] or "no-new-privileges:true" not in (ov.get("security_opt") or []):
    fail("EXPORTER-HARDEN", "exporter needs read_only, cap_drop [ALL], no-new-privileges")
if str(ov.get("user", "0")).split(":")[0] in ("0", "root", ""):
    fail("EXPORTER-HARDEN", "exporter must run as a non-root user")
if ov.get("ports"):
    fail("EXPORTER-HARDEN", "exporter must not publish ports")
if "--no-collector.slab" not in (ov.get("command") or []):
    fail("EXPORTER-SLAB", "exporter command lacks --no-collector.slab (per-slab series are high cardinality)")
ot = (ex_files["compose.observability.tls.yml"].get("services") or {}).get("exporter") or {}
tcmd = " ".join(ot.get("command") or [])
need_tls = ("--memcached.tls.enable", "--memcached.tls.ca-file=", "--memcached.tls.cert-file=", "--memcached.tls.key-file=", "--memcached.tls.server-name=")
if ot.get("image") != eref or "insecure-skip-verify" in tcmd or not all(x in tcmd for x in need_tls):
    fail("EXPORTER-TLS", "exporter TLS overlay must pin the image and verify the server with ca/cert/key/server-name, never skip verification")

# ---------- key permissions ----------
def eff_user(u):  # the default of a ${VAR:-default} interpolation: what runs when the operator sets nothing
    return re.sub(r"\$\{[A-Za-z_]+:-([0-9]+)\}", r"\1", str(u or ""))
for fname, svcname, pool in (("compose.tls.yml", "memcached", files), ("compose.observability.tls.yml", "exporter", ex_files)):
    u = eff_user(((pool[fname].get("services") or {}).get(svcname) or {}).get("user"))
    if not re.fullmatch(r"[1-9][0-9]*:[1-9][0-9]*", u):
        fail("TLS-USER", f"{fname}: {svcname} needs a numeric non-root user (MEMCACHED_UID/GID interpolation), got {u!r}")
init = os.path.join(unit, "tls", "tls-init.sh")
ilines = [l.split("#")[0].strip() for l in (open(init).read().splitlines() if os.path.exists(init) else [])]
first_ssl = next((i for i, l in enumerate(ilines) if l.startswith(("openssl", "mkdir"))), len(ilines))
if not any(re.fullmatch(r"umask\s+0?77", l) for l in ilines[:first_ssl]):
    fail("TLS-KEYMODE", "tls-init.sh: `umask 077` must come before anything is created")
if not any(re.fullmatch(r"chmod\s+0?700\s+\"\$dir\"", l) for l in ilines):
    fail("TLS-KEYMODE", "tls-init.sh: the output directory must be chmod 0700")
keymode = False
for l in ilines:
    m = re.match(r"chmod\s+(\S+)\s+(.*)", l)
    if not m:
        continue
    mode, targets = m.group(1), m.group(2).split()
    if targets == ['"$dir"']:
        continue  # the directory itself is checked above
    if all(t.endswith(".crt") for t in targets):
        if mode not in ("0644", "644", "0600", "600"):
            fail("TLS-KEYMODE", f"tls-init.sh: unexpected certificate mode {mode}")
    elif all(t.endswith(".key") for t in targets):
        keymode = keymode or mode in ("0600", "600")
        if mode not in ("0600", "600"):
            fail("TLS-KEYMODE", f"tls-init.sh: private keys must be 0600, found chmod {mode} {m.group(2)}")
    else:
        fail("TLS-KEYMODE", f"tls-init.sh: chmod must name only *.crt or only *.key: {l}")
if not keymode:
    fail("TLS-KEYMODE", "tls-init.sh: an explicit `chmod 0600 ./*.key` is required")

# ---------- secrets ----------
pem = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")
for dp, _, fns in os.walk(unit):
    for fn in fns:
        p = os.path.join(dp, fn)
        rel = os.path.relpath(p, root)
        if os.path.basename(dp) == "secrets" and fn != ".gitignore" and not fn.endswith(".example"):
            fail("SECRET-FILE", f"{rel}: only *.example files may sit in secrets/")
        try:
            if pem.search(open(p, errors="ignore").read()):
                fail("SECRET-PEM", f"{rel} contains a private key")
        except OSError:
            pass
gp = os.path.join(unit, ".gitignore")
if ".env" not in (open(gp).read().split() if os.path.exists(gp) else []):
    fail("GITIGNORE", "memcached/.gitignore must ignore .env")

# ---------- ring + README ----------
try:
    ring = json.load(open(os.path.join(unit, "ring.json")))
    if not ring.get("nodes") or not ring.get("hash") or "version" not in ring or not all("address" in n and "weight" in n for n in ring["nodes"]):
        fail("RING", "ring.json needs version, hash and nodes with address and weight")
    else:
        if ring["hash"] not in ("ketama-md5",):
            fail("RING", f"ring.json hash {ring['hash']!r} is not in the allowlist (ketama-md5)")
        if any(not isinstance(n["weight"], int) or n["weight"] < 1 for n in ring["nodes"]):
            fail("RING", "ring.json weights must be integers >= 1")
        want = [f"memcached:{flags.get('compose.yml', {}).get('-p')}"]
        got = [n["address"] for n in ring["nodes"]]
        if got != want:
            fail("RING", f"ring.json addresses {got} differ from the compose service:port {want}")
        envs = [l.split("=", 1)[1].strip() for l in open(os.path.join(unit, ".env.example")) if l.startswith("MEMCACHED_SERVERS=")]
        if envs != [",".join(got)]:
            fail("RING", f".env.example MEMCACHED_SERVERS {envs} differs from ring.json {got}")
except (OSError, ValueError):
    fail("RING", "ring.json missing or not JSON")
try:
    readme = " ".join(open(os.path.join(unit, "README.md")).read().split()).lower()
    for needle in ("Scaling Memcache at Facebook", "ring.json", "meta protocol", "no maintained client"):
        if needle.lower() not in readme:
            fail("README", f"README.md does not mention {needle!r}")
except OSError:
    fail("README", "README.md missing")

# ---------- CLIENT.md: the guarded operations a service implements on this store ----------
try:
    client = " ".join(open(os.path.join(unit, "CLIENT.md")).read().split())
    for ct in ("aside", "write_through", "stampede", "negative", "two_tier", "guards", "swr", "read_through", "ttl_jitter", "write_behind"):
        if f"cache-patterns/patterns/contracts/{ct}.md" not in client:
            fail("CLIENT-DOC", f"CLIENT.md does not link contracts/{ct}.md")
    for needle in ("gets", "cas", "add", "NOT_FOUND", "NOT_STORED", "whole seconds", "ceil", "two keys", "fail open", "timeout", "TLS", "cache-memcached-guards-live.sh"):
        if needle.lower() not in client.lower():
            fail("CLIENT-DOC", f"CLIENT.md does not mention {needle!r}")
except OSError:
    fail("CLIENT-DOC", "memcached/CLIENT.md missing")
try:
    readme_raw = open(os.path.join(unit, "README.md")).read()
    if not re.search(r"^## Not done$", readme_raw, re.M):
        fail("README", "README.md has no `## Not done` section")
    if "CLIENT.md" not in readme_raw:
        fail("README", "README.md does not point to CLIENT.md")
except OSError:
    pass
for rel in ("cache-memcached-guards-live.sh", "cache-memcached-guards-probe.py"):
    if not os.path.isfile(os.path.join(root, "scripts", rel)):
        fail("CLIENT-DOC", f"scripts/{rel} missing: the guarded sequences of CLIENT.md would be unproven")

# ---------- observability parity ----------
obs = os.path.join(unit, "observability")
req, dash = [], set()
try:
    for line in open(os.path.join(obs, "required-metrics.txt")):
        if line.strip() and not line.startswith("#"):
            name = line.split("#", 1)[0].strip()
            req.append(name)
            if "dashboard-only" in line:
                dash.add(name)
    runbook = open(os.path.join(obs, "RUNBOOK.md")).read()
except OSError:
    fail("FILE", "observability/required-metrics.txt or RUNBOOK.md missing")
    runbook = ""
rules = [r for g in (load(os.path.join(obs, "alerts", "memcached.rules.yml")).get("groups") or []) for r in g.get("rules", [])]
tests = load(os.path.join(obs, "alerts", "memcached.rules.test.yml")).get("tests") or []
anchors = {re.sub(r"[^a-z0-9 -]", "", h.lower()).replace(" ", "-") for h in re.findall(r"^#+\s+(.*)$", runbook, re.M)}
used, fires, quiet, undecl, known = set(), set(), set(), set(), {r["alert"] for r in rules}
for r in rules:
    names = set(re.findall(r"\bmemcached_[a-z_]+", r["expr"]))
    used |= names
    for nme in sorted(names - set(req)):
        fail("UNKNOWN-METRIC", f"{r['alert']} uses {nme}, absent from required-metrics.txt")
    ann, lab = r.get("annotations") or {}, r.get("labels") or {}
    for k in ("summary", "description", "runbook"):
        if not ann.get(k):
            fail("ANNOTATION", f"{r['alert']} lacks annotation {k}")
    if not lab.get("severity"):
        fail("ANNOTATION", f"{r['alert']} lacks label severity")
    rb = str(ann.get("runbook", ""))
    if rb and not rb.startswith("RUNBOOK.md#"):
        fail("RUNBOOK-ANCHOR", f"{r['alert']} runbook must be RUNBOOK.md#<heading>")
    elif rb and rb.split("#", 1)[1] not in anchors:
        fail("RUNBOOK-ANCHOR", f"{r['alert']} points at {rb}, no such heading")
sev_of = {r["alert"]: (r.get("labels") or {}).get("severity") for r in rules}
for t in tests:
    for a in t.get("alert_rule_test") or []:
        if a["alertname"] not in known:
            fail("TEST-ORPHAN", f"test {t.get('name')} names unknown alert {a['alertname']}")
        ex = a.get("exp_alerts")
        if ex is None: undecl.add(a["alertname"])   # omitted key, bare key, null and ~ all read as [] to the rule tool: the case must be STATED
        else:
            (fires if ex else quiet).add(a["alertname"])
            for e_ in ex:   # a firing entry carries the rule's own severity, else it cannot match what the rule raises
                if ((e_ or {}).get("exp_labels") or {}).get("severity") != sev_of.get(a["alertname"]) and a["alertname"] in known:
                    fail("NO-FIRING-TEST", f"a firing exp_alerts entry of {a['alertname']} has no exp_labels severity equal to the rule's ({sev_of.get(a['alertname'])})")
for al in sorted(undecl):
    fail("NO-QUIET-TEST", f"the alert_rule_test for {al} has no exp_alerts value in memcached.rules.test.yml: add `exp_alerts: []` (a quiet case) or `exp_alerts:` with the expected alerts (a firing case)")
for al in sorted(known):
    if al not in fires:
        fail("NO-FIRING-TEST", f"{al} has no test case in which it fires")
    if al not in quiet:
        fail("NO-QUIET-TEST", f"{al} has no test case in which it stays quiet")
for n in req:
    if n not in used and n not in dash:
        fail("ORPHAN-METRIC", f"{n} is used by no alert and is not marked dashboard-only")

print("\n".join(fails))
print(f"cache-memcached-check: {'FAIL ' + str(len(fails)) if fails else 'OK'}")
sys.exit(1 if fails else 0)
PY
