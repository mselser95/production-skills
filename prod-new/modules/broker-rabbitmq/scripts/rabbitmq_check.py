#!/usr/bin/env python3
"""rabbitmq_check.py - the rules of scripts/rabbitmq-check.sh (no docker, no network; one rule runs a cut-out function, see below, and is a guard against honest drift, not a sandbox).

  python3 -I -B rabbitmq_check.py <module-root> [--manifest]

Prints `RED <rule>: <why>` per violation, nothing else. Exit 0 when none, 1 otherwise.
Which rules read what: the rules over image.lock, compose.yml, conf, definitions.json (parsed as JSON), alerts, README and Makefile read
COMMENT-STRIPPED text (a phrase in a comment can neither satisfy nor trip them). The rules over scripts/rabbitmq-live.sh read shell text
with comments dropped and quoted strings blanked, and read function bodies and case arms up to their matching brace / `;;`. The rules over
scripts/amqp_probe.py (prefetch, confirms or transactions, manual ack) read its SYNTAX TREE (ast), not its text.
Trust model: guards against MISTAKES in the module's own files, not an adversary editing the gate: they catch honest drift (a drill
dropped, a consumer without prefetch, an unpinned client), not a script that fakes them.
One rule executes code from the file it checks: the body of `inv()` is cut from rabbitmq-live.sh and run under `bash -c` with a stub `rc`, a reduced PATH
(a scratch directory holding only the few coreutils the body names), that directory as cwd and a 20 s timeout, to judge what it does on a failed or empty
read; nothing else is executed. A command the stub does not provide is a finding naming it, never a run; an absolute path or a redirection in the body is NOT confined (a guard against honest drift, not a sandbox).
The timeout may be shortened by RABBITMQ_CHECK_INV_TIMEOUT_S (selftest only); anything that is not a number in (0, 600] (abc, inf, nan, 0, a negative) falls back to 20 s.
Alert-test cases are read in both YAML styles: the one-line flow form (`- {eval_time: .., alertname: A, exp_alerts: ..}`) and the block form.
"""
import ast, datetime, json, os, re, shutil, signal, subprocess, sys, tempfile, warnings

root = os.path.abspath(sys.argv[1])
manifest = "--manifest" in sys.argv[2:]
rmq = os.path.join(root, "rabbitmq")
out = []
unusable = set()   # files that are missing, unreadable, not UTF-8 or (the live script) cut off by an unterminated heredoc: ONE finding each, and the rules that read them are skipped


def red(rule, why):
    out.append("RED %s: %s" % (rule, why))


def rd(rel):
    p = os.path.join(rmq, rel)
    try:
        with open(p, newline="") as fh:
            return fh.read()
    except OSError:
        red("closed-world", ("rabbitmq/%s cannot be read" if os.path.exists(p) else "missing file rabbitmq/%s") % rel)
    except ValueError:
        red("closed-world", "rabbitmq/%s is not UTF-8 text" % rel)
    unusable.add("rabbitmq/" + rel)
    return ""


_slurped = {}


def slurp(rel):
    """Text of <root>/<rel> (read once, reported once): None when it cannot be opened (a missing file is the closed-world rule's finding; an unreadable
    one gets ONE here), "" (and ONE finding naming the file) when it is not UTF-8; never a traceback. Either way the file joins `unusable`."""
    if rel in _slurped:
        return _slurped[rel]
    path = os.path.join(root, rel)
    try:
        with open(path) as fh:
            _slurped[rel] = fh.read()
    except OSError:
        if os.path.exists(path):
            red("closed-world", "%s cannot be read" % rel)
        unusable.add(rel)
        _slurped[rel] = None
    except ValueError:
        red("closed-world", "%s is not UTF-8 text" % rel)
        unusable.add(rel)
        _slurped[rel] = ""
    return _slurped[rel]


def strip_hash(text):
    """Drop full-line comments and ` #...` tails (a # glued to a word, as in RUNBOOK.md#X, is kept)."""
    lines = []
    for ln in text.split("\n"):
        if ln.lstrip().startswith("#"):
            continue
        lines.append(re.sub(r"\s#.*$", "", ln))
    return "\n".join(lines)


def size_bytes(v):
    m = re.fullmatch(r"(\d+)(KiB|MiB|GiB|KB|MB|GB)", v)
    if not m:
        return None
    mult = {"KiB": 1024, "MiB": 1024 ** 2, "GiB": 1024 ** 3, "KB": 1000, "MB": 1000 ** 2, "GB": 1000 ** 3}[m.group(2)]
    return int(m.group(1)) * mult


# ---- closed world: the file list of the module is exactly this ------------------------------------
EXPECTED = {
    ".env.example", ".gitignore", "Makefile", "README.md", "compose.yml", "image.lock",
    "bootstrap/gen-secrets.sh", "conf/enabled_plugins", "conf/rabbitmq.conf", "definitions/definitions.json",
    "observability/RUNBOOK.md", "observability/required-metrics.txt",
    "observability/alerts/rabbitmq.rules.yml", "observability/alerts/rabbitmq.rules.test.yml", "secrets/.gitignore",
}
found = set()
for dp, dn, fn in os.walk(rmq):
    for f in fn:
        found.add(os.path.relpath(os.path.join(dp, f), rmq))
for f in sorted(found - EXPECTED):
    red("closed-world", "unexpected file rabbitmq/%s (secrets and local state never enter the tree)" % f)
SCRIPTS = ["rabbitmq-check.sh", "rabbitmq_check.py", "rabbitmq-live.sh", "rabbitmq-verify.sh", "rabbitmq_defs.py", "amqp_probe.py", "repo_units.py"]
for s in SCRIPTS:
    if not os.path.isfile(os.path.join(root, "scripts", s)):
        red("closed-world", "missing script scripts/" + s)
if os.path.exists(os.path.join(rmq, ".env")):
    red("secrets", ".env committed")
for dp, dn, fn in os.walk(rmq):
    for f in fn:
        p = os.path.join(dp, f)
        if f == ".erlang.cookie" or f.endswith((".pem", ".key", ".crt")):
            red("secrets", "key material file rabbitmq/%s" % os.path.relpath(p, rmq))
        try:
            with open(p, errors="replace") as fh:
                if re.search(r"-----BEGIN [A-Z ]*(PRIVATE KEY|CERTIFICATE)", fh.read()):
                    red("secrets", "PEM block in rabbitmq/%s" % os.path.relpath(p, rmq))
        except OSError:
            pass

# ---- pins -----------------------------------------------------------------------------------------
lock = {}
for ln in rd("image.lock").split("\n"):
    m = re.match(r"^([A-Za-z0-9_./-]+)\s*=\s*(.*)$", ln.strip())
    if m and not ln.lstrip().startswith("#"):
        lock[m.group(1)] = m.group(2).strip()
for k in ("server", "prometheus", "cli"):
    img, tag, dg = lock.get(k + ".image", ""), lock.get(k + ".tag", ""), lock.get(k + ".digest", "")
    if not img or not tag:
        red("pins", "%s: image or tag missing in image.lock" % k)
        continue
    if tag == "latest":
        red("pins", "%s: tag is latest" % k)
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", dg):
        red("pins", "%s: digest is not sha256:<64 hex>" % k)
for k, v in lock.items():
    if re.match(r"(server|cli)\.digest\.", k) and not re.fullmatch(r"sha256:[0-9a-f]{64}", v):
        red("pins", "%s is not sha256:<64 hex>" % k)
if not lock.get("server.tag", "").startswith(lock.get("server.version", "\0")):
    red("pins", "server.tag does not match server.version")
try:
    age = (datetime.date.fromisoformat(lock["verified_utc"]) - datetime.date.fromisoformat(lock["server.release_utc"])).days
    if age < 7:
        red("pins", "server release is %d days old at verified_utc (minimum 7)" % age)
except (KeyError, ValueError) as e:
    red("pins", "verified_utc / server.release_utc missing or not YYYY-MM-DD: %s" % e)
try:
    age = (datetime.date.fromisoformat(lock["verified_utc"]) - datetime.date.fromisoformat(lock["cli.release_utc"])).days
    if age < 7:
        red("pins", "cli (client) image is %d days old at verified_utc (minimum 7)" % age)
except (KeyError, ValueError) as e:
    red("pins", "cli.release_utc missing or not YYYY-MM-DD: %s" % e)
# staleness: the server AND client pins carry one verified_utc; a lock not re-verified for more than a year is red (UTC today, whole days)
try:
    stale = (datetime.datetime.now(datetime.timezone.utc).date() - datetime.date.fromisoformat(lock["verified_utc"])).days
    if stale > 365:
        red("pins", "image.lock verified_utc is %d days old (limit 365): re-verify the server and client pins and bump verified_utc" % stale)
except (KeyError, ValueError):
    pass
for k in ("cli.digest.linux/amd64", "cli.digest.linux/arm64"):
    if k not in lock:
        red("pins", "%s missing in image.lock" % k)

# ---- compose --------------------------------------------------------------------------------------
compose = strip_hash(rd("compose.yml"))
ref = "%s:%s@%s" % (lock.get("server.image", "?"), lock.get("server.tag", "?"), lock.get("server.digest", "?"))
imgs = re.findall(r"(?m)^\s+image:\s*(\S+)\s*$", compose)
if not imgs or any(i != ref for i in imgs):
    red("compose-lock", "every compose image must be %s (image.lock); found %s" % (ref, imgs))
blocks, cur = {}, None
for ln in compose.split("\n"):
    m = re.match(r"^  ([a-z][a-z0-9-]*):\s*$", ln)
    if m:
        cur = m.group(1)
        blocks[cur] = ""
    elif re.match(r"^\S", ln):
        cur = None
    elif cur:
        blocks[cur] += ln + "\n"
b = blocks.get("rabbitmq", "")
if not b:
    red("hardening", "no rabbitmq service in compose.yml")
for rx, why in (
    (r'(?m)^\s+user:\s*"\$\{RABBITMQ_UID:-100\}:\$\{RABBITMQ_GID:-101\}"\s*$', "the broker must run as RABBITMQ_UID:RABBITMQ_GID (non-root, owner of the 0600 secrets)"),
    (r"(?m)^\s+read_only:\s*true\s*$", "read-only root filesystem"),
    (r"(?m)^\s+cap_drop:\s*\[ALL\]\s*$", "cap_drop ALL"),
    (r"no-new-privileges:true", "no-new-privileges"),
    (r"(?m)^\s+pids_limit:\s*[1-9]\d*\s*$", "pids limit"),
    (r"(?m)^\s+cpus:\s*[0-9.]+\s*$", "cpu limit"),
    (r"(?m)^\s+mem_limit:\s*[1-9]\d*[mg]\s*$", "memory limit"),
    (r"(?m)^\s+healthcheck:\s*$", "healthcheck"),
):
    if not re.search(rx, b):
        red("hardening", why)
for rx, why in ((r"privileged:\s*true", "privileged"), (r"cap_add:", "cap_add on the broker"), (r"network_mode:\s*[\"']?host", "host networking"),
                (r"pid:\s*[\"']?host", "host pid namespace"), (r"/var/run/docker\.sock", "docker socket mounted")):
    if re.search(rx, b):
        red("hardening", why)
vi = blocks.get("volume-init", "")
for cap in re.findall(r"(?m)^\s+cap_add:\s*\[([^\]]*)\]", vi):
    if cap.strip() != "CHOWN":
        red("hardening", "volume-init may only add CHOWN, adds %s" % cap)
for ln in compose.split("\n"):
    m = re.match(r"^\s*-\s*\"?([^\"]+?)\"?\s*$", ln)
    if m and "/run/secrets/" in m.group(1) and not m.group(1).endswith(":ro"):
        red("hardening", "secret mount is not read-only: %s" % m.group(1).strip())
# published ports: loopback only, and never the metrics / epmd / distribution ports
for m in re.finditer(r"(?m)^[ \t]+ports:[ \t]*\n((?:[ \t]+-.*\n)+)", compose):
    for ln in m.group(1).strip().split("\n"):
        v = ln.strip().lstrip("-").strip().strip('"')
        if not v.startswith("127.0.0.1:"):
            red("exposure", "publishes a port beyond 127.0.0.1: %s" % v)
        if re.search(r"(15692|5672:|:5672|4369|25672|15672)(?!\d)", v.replace("5671", "").replace("15671", "")):
            red("exposure", "publishes a port that must stay inside the container network: %s" % v)
# no secret in env or argv: no env_file at all, and the environment keys are an explicit allowlist
if re.search(r"(?m)^\s*env_file\s*:", compose):
    red("secrets", "compose uses env_file: secrets reach the process as environment; mount files instead")
ENV_ALLOW = {"RABBITMQ_SERVER_ADDITIONAL_ERL_ARGS"}
env = re.search(r"(?m)^([ \t]+)environment:[ \t]*\n((?:\1[ \t]+\S.*\n)+)", b)
for ln in (env.group(2).split("\n") if env else []):
    mk = re.match(r"\s*(?:-\s*)?[\"']?([A-Za-z_][A-Za-z0-9_]*)[\"']?\s*[:=]", ln)   # map form `K: v` and list form `- K=v`
    if mk and mk.group(1) not in ENV_ALLOW:
        red("secrets", "environment key %s is not in the allowlist %s" % (mk.group(1), sorted(ENV_ALLOW)))
    if re.search(r"(?i)pass|secret|token|cookie|key", ln):
        red("secrets", "environment carries something secret-looking: %s" % ln.strip())
if re.search(r"(?mi)^\s+command:.*(pass|secret|cookie)", compose) or re.search(r"RABBITMQ_DEFAULT_(USER|PASS)|ERLANG_COOKIE", compose):
    red("secrets", "compose passes a credential through command/env (RABBITMQ_DEFAULT_*, ERLANG_COOKIE, --password): use files")

# ---- conf -----------------------------------------------------------------------------------------
conf_raw = rd("conf/rabbitmq.conf")
if "\r" in conf_raw:
    red("conf-strict", "carriage return in conf/rabbitmq.conf")
conf, seen = {}, {}
for n, ln in enumerate(conf_raw.split("\n"), 1):
    if not ln.strip() or ln.lstrip().startswith("#"):
        continue
    m = re.fullmatch(r"([a-z][a-z0-9_.]*) = ([^\s#;,][^#;,]*[^\s#;,]|[^\s#;,])", ln)
    if not m:
        red("conf-strict", "conf/rabbitmq.conf:%d is not the canonical `key = value` line (no inline comment, ';', ',', stray spaces): %r" % (n, ln))
        continue
    if m.group(1) in conf:
        red("conf-strict", "conf/rabbitmq.conf has key %r twice (the last one wins)" % m.group(1))
    conf[m.group(1)] = m.group(2)
EXACT = {
    "default_queue_type": "quorum", "listeners.tcp": "none", "listeners.ssl.default": "5671",
    "ssl_options.cacertfile": "/run/secrets/ca.pem", "ssl_options.certfile": "/run/secrets/server.pem", "ssl_options.keyfile": "/run/secrets/server.key",
    "ssl_options.verify": "verify_none", "ssl_options.fail_if_no_peer_cert": "false", "ssl_options.versions.1": "tlsv1.3", "ssl_options.versions.2": "tlsv1.2",
    "management.ssl.port": "15671", "management.ssl.cacertfile": "/run/secrets/ca.pem", "management.ssl.certfile": "/run/secrets/server.pem",
    "management.ssl.keyfile": "/run/secrets/server.key", "prometheus.tcp.port": "15692",
    "definitions.import_backend": "local_filesystem", "definitions.local.path": "/run/secrets/definitions.json", "definitions.skip_if_unchanged": "true",
}
TUNED = ("vm_memory_high_watermark.absolute", "disk_free_limit.absolute", "consumer_timeout", "max_message_size", "max_channels_per_connection", "heartbeat")
for k, v in EXACT.items():
    if k not in conf:
        red("conf-required", "conf/rabbitmq.conf lacks %s" % k)
    elif conf[k] != v:
        red("conf-required", "%s = %s is not the canonical line (%s)" % (k, conf[k], v))
for k in TUNED:
    if k not in conf:
        red("conf-required", "conf/rabbitmq.conf lacks %s" % k)
for k in sorted(set(conf) - set(EXACT) - set(TUNED)):
    red("conf-strict", "unknown or forbidden key %s (loopback_users, default_user/default_pass, listeners.tcp.*, mnesia/mirroring keys are refused)" % k)
wm, df = size_bytes(conf.get("vm_memory_high_watermark.absolute", "")), size_bytes(conf.get("disk_free_limit.absolute", ""))
if wm is None:
    red("conf-required", "vm_memory_high_watermark.absolute must be an absolute size such as 768MiB")
if df is None:
    red("conf-required", "disk_free_limit.absolute must be an absolute size such as 1GB")
mem = re.search(r"(?m)^\s+mem_limit:\s*(\d+)([mg])\s*$", b)
if wm is not None and mem:
    lim = int(mem.group(1)) * (1024 ** 2 if mem.group(2) == "m" else 1024 ** 3)
    if wm >= lim:
        red("conf-required", "vm_memory_high_watermark.absolute (%d) must stay below the container mem_limit (%d): an alarm is a throttle, the OOM killer is not" % (wm, lim))
if wm is not None and df is not None and df < wm:
    red("conf-required", "disk_free_limit.absolute must be at least the memory watermark (RabbitMQ doc: a full memory page-out needs the room)")
for k, lo, hi in (("consumer_timeout", 1, 3600000 * 4), ("max_message_size", 1, 134217728), ("max_channels_per_connection", 1, 2047), ("heartbeat", 1, 300)):
    v = conf.get(k, "")
    if not (v.isdigit() and lo <= int(v) <= hi):
        red("conf-required", "%s = %r must be an integer in [%d, %d]" % (k, v, lo, hi))
plugins = rd("conf/enabled_plugins").strip()
if not re.fullmatch(r"\[rabbitmq_management,rabbitmq_prometheus\]\.", plugins):
    red("plugins", "conf/enabled_plugins must be exactly [rabbitmq_management,rabbitmq_prometheus]. (found %r)" % plugins)

# ---- definitions ----------------------------------------------------------------------------------
def no_dups(pairs):
    d = {}
    for k, v in pairs:
        if k in d:
            red("definitions-schema", "duplicate key %r in definitions.json" % k)
        d[k] = v
    return d


try:
    defs = json.loads(rd("definitions/definitions.json"), object_pairs_hook=no_dups)
except ValueError as e:
    red("definitions-schema", "definitions.json does not parse: %s" % e)
    defs = {}
KNOWN = {"rabbit_version", "users", "vhosts", "permissions", "topic_permissions", "parameters", "global_parameters", "policies", "exchanges", "queues", "bindings"}
for k in sorted(set(defs) - KNOWN):
    red("definitions-schema", "unknown top-level key %r" % k)
users, vhosts = defs.get("users", []), [v.get("name") for v in defs.get("vhosts", [])]
for v in defs.get("vhosts", []):
    if v.get("name") == "/":
        red("definitions-schema", "the default vhost / must not exist (use a named vhost)")
    if (v.get("metadata") or {}).get("default_queue_type") != "quorum":
        red("definitions-schema", "vhost %s lacks metadata.default_queue_type = quorum" % v.get("name"))
if not vhosts:
    red("definitions-schema", "no vhost")
queues = defs.get("queues", [])
if not queues:
    red("definitions-schema", "no queue")
for q in queues:
    nm = q.get("name")
    if (q.get("arguments") or {}).get("x-queue-type") != "quorum":
        red("definitions-schema", "queue %s is not x-queue-type quorum" % nm)
    if q.get("durable") is not True or q.get("auto_delete") is not False or q.get("exclusive"):
        red("definitions-schema", "queue %s must be durable, not auto-delete, not exclusive" % nm)
    if q.get("vhost") not in vhosts:
        red("definitions-schema", "queue %s is in unknown vhost %s" % (nm, q.get("vhost")))
for x in defs.get("exchanges", []):
    if x.get("durable") is not True or x.get("auto_delete") is not False:
        red("definitions-schema", "exchange %s must be durable and not auto-delete" % x.get("name"))
for p in defs.get("policies", []):
    if set(p.get("definition", {})) & {"ha-mode", "ha-params", "ha-sync-mode"}:
        red("definitions-schema", "policy %s uses classic mirroring keys (removed in 4.0)" % p.get("name"))

# effective policy per queue: the highest-priority matching policy of its vhost (RabbitMQ applies one)
def effective(q):
    best = None
    for p in defs.get("policies", []):
        if p.get("vhost") == q.get("vhost") and p.get("apply-to") in ("queues", "classic_queues", "quorum_queues", "all") and re.search(p.get("pattern", "$^"), q.get("name", "")):
            if best is None or p.get("priority", 0) > best.get("priority", 0):
                best = p
    return (best or {}).get("definition", {})


exch = {(x.get("vhost"), x.get("name")) for x in defs.get("exchanges", [])}
work = []
for q in queues:
    d = effective(q)
    nm = q.get("name")
    for key in ("max-length", "max-length-bytes"):
        if not (isinstance(d.get(key), int) and d[key] > 0):
            red("definitions-dlq", "queue %s has no effective %s (an unbounded queue ends in a memory/disk alarm)" % (nm, key))
    if d.get("overflow") != "reject-publish":
        red("definitions-dlq", "queue %s: overflow must be reject-publish (drop-head silently loses messages)" % nm)
    if "dead-letter-exchange" in d:
        work.append((q, d))
if not work:
    red("definitions-dlq", "no queue dead-letters: the template needs a work queue with a dead-letter exchange")
for q, d in work:
    nm = q.get("name")
    dl = d.get("delivery-limit")
    if not (isinstance(dl, int) and not isinstance(dl, bool) and 1 <= dl <= 100):
        red("definitions-dlq", "queue %s: delivery-limit must be a finite integer 1..100 (-1 is an endless poison loop), found %r" % (nm, dl))
    if d.get("dead-letter-strategy") != "at-least-once":
        red("definitions-dlq", "queue %s: dead-letter-strategy must be at-least-once" % nm)
    dx = d.get("dead-letter-exchange")
    if (q.get("vhost"), dx) not in exch:
        red("definitions-dlq", "queue %s: dead-letter exchange %s is not declared" % (nm, dx))
    rk = d.get("dead-letter-routing-key")
    dest = [bd for bd in defs.get("bindings", []) if bd.get("source") == dx and bd.get("vhost") == q.get("vhost") and bd.get("destination_type") == "queue" and (rk is None or bd.get("routing_key") == rk)]
    if not dest:
        red("definitions-dlq", "queue %s: no queue is bound to %s with routing key %r: dead letters would be dropped" % (nm, dx, rk))
    for bd in dest:
        dq = [x for x in queues if x.get("name") == bd.get("destination") and x.get("vhost") == bd.get("vhost")]
        if not dq:
            red("definitions-dlq", "binding target %s is not a declared queue" % bd.get("destination"))
        elif "dead-letter-exchange" in effective(dq[0]):
            red("definitions-dlq", "dead-letter queue %s dead-letters again (a loop)" % bd.get("destination"))
dlx = {(d.get("dead-letter-exchange")) for _, d in work}
dlq = {bd.get("destination") for bd in defs.get("bindings", []) if bd.get("source") in dlx}
perms = defs.get("permissions", [])
names = [u.get("name") for u in users]
for u in users:
    nm = u.get("name", "")
    if nm == "guest":
        red("definitions-auth", "user guest must not exist")
    if "password" in u or u.get("password_hash") != "@HASH:%s@" % nm:
        red("definitions-auth", "user %s: password_hash must be the placeholder @HASH:%s@ (no plaintext, no real hash in the tree)" % (nm, nm))
    if u.get("hashing_algorithm") != "rabbit_password_hashing_sha256":
        red("definitions-auth", "user %s: hashing_algorithm must be rabbit_password_hashing_sha256" % nm)
    tags = u.get("tags", [])
    if nm != "admin" and set(tags) - {"monitoring"}:
        red("definitions-auth", "user %s has tags %s: only admin is an administrator, only monitoring is allowed elsewhere" % (nm, tags))
if "admin" not in names or "administrator" not in next((u.get("tags", []) for u in users if u.get("name") == "admin"), []):
    red("definitions-auth", "no admin user with the administrator tag (the bootstrap and the only management writer)")
if len(names) != len(set(names)):
    red("definitions-auth", "duplicate user names")
WILD = re.compile(r"\.\*|\.\+|\||\[\^")
for pm in perms:
    u, vh = pm.get("user"), pm.get("vhost")
    if u not in names:
        red("definitions-auth", "permission for unknown user %s" % u)
    if vh not in vhosts:
        red("definitions-auth", "permission on unknown vhost %s" % vh)
    if u == "admin":
        continue
    if pm.get("configure") != "^$":
        red("definitions-auth", "user %s: configure must be ^$ (only admin declares or deletes objects)" % u)
    for k in ("write", "read"):
        pat = pm.get(k, "")
        if not (pat.startswith("^") and pat.endswith("$")) or WILD.search(pat.replace("\\.", "")):
            red("definitions-auth", "user %s: %s pattern %r must be anchored ^...$ with no wildcard" % (u, k, pat))
        else:
            if k == "write" and any(re.search(pat, d) for d in dlx if d):
                red("definitions-auth", "user %s may write to the dead-letter exchange (dead-lettering is the broker's job)" % u)
            if k == "read" and any(re.search(pat, d) for d in dlq if d):
                red("definitions-auth", "user %s may read the dead-letter queue (inspection is an admin task)" % u)
PIN = {"app": {"configure": "^$", "write": "^orders\\.ex$", "read": "^orders\\.work$"}, "monitor": {"configure": "^$", "write": "^$", "read": "^$"}}
for pm in perms:
    u = pm.get("user")
    if u == "admin":
        continue
    want = PIN.get(u)
    if want is None:
        red("definitions-auth", "user %s is not one of the pinned non-admin users %s" % (u, sorted(PIN)))
    elif {k: pm.get(k) for k in want} != want:
        red("definitions-auth", "user %s permissions %s differ from the pinned %s (the default exchange amq.default reaches ANY queue by name)" % (u, {k: pm.get(k) for k in want}, want))
if len([p for p in perms if p.get("user") != "admin"]) != len({p.get("user") for p in perms if p.get("user") != "admin"}):
    red("definitions-auth", "a non-admin user has more than one permission entry")
for sec in ("parameters", "global_parameters", "topic_permissions"):
    if defs.get(sec):
        red("definitions-schema", "%s must be absent or empty (shovel/federation links and topic permissions are not shipped)" % sec)
if {(x.get("vhost"), x.get("name"), x.get("type")) for x in defs.get("exchanges", [])} != {("app", "orders.ex", "direct"), ("app", "orders.dlx", "direct")}:
    red("definitions-schema", "the exchanges must be exactly orders.ex and orders.dlx (direct) in vhost app")
if {(q.get("vhost"), q.get("name")) for q in queues} != {("app", "orders.work"), ("app", "orders.dead")}:
    red("definitions-schema", "the queues must be exactly orders.work and orders.dead in vhost app")
if sorted((bd.get("vhost"), bd.get("source"), bd.get("destination"), bd.get("destination_type"), bd.get("routing_key")) for bd in defs.get("bindings", [])) != sorted([("app", "orders.ex", "orders.work", "queue", "orders.created"), ("app", "orders.dlx", "orders.dead", "queue", "orders.dead")]):
    red("definitions-schema", "the bindings must be exactly orders.ex->orders.work (orders.created) and orders.dlx->orders.dead (orders.dead), both queue bindings")
POLICIES = {
    "orders-work": ("^orders\\.work$", "queues", 10, {"delivery-limit": 5, "max-length": 10000, "max-length-bytes": 104857600, "overflow": "reject-publish",
                    "dead-letter-exchange": "orders.dlx", "dead-letter-routing-key": "orders.dead", "dead-letter-strategy": "at-least-once"}),
    "orders-dead": ("^orders\\.dead$", "queues", 10, {"max-length": 100000, "max-length-bytes": 1073741824, "overflow": "reject-publish"}),
}
for pol in defs.get("policies", []):
    want = POLICIES.get(pol.get("name"))
    if want and (pol.get("pattern"), pol.get("apply-to"), pol.get("priority"), pol.get("definition")) != want:
        red("definitions-schema", "policy %s must be exactly pattern %s, apply-to %s, priority %s, definition %s (a tie or a wider pattern lets another policy win)" % ((pol.get("name"),) + want))
for q in queues:
    if q.get("arguments") != {"x-queue-type": "quorum"}:
        red("definitions-schema", "queue %s arguments must be exactly {\"x-queue-type\": \"quorum\"}: the policy carries the rest, and a queue argument can override a policy (found %s)" % (q.get("name"), q.get("arguments")))
if sorted(vhosts) != ["app"]:
    red("definitions-schema", "the vhosts must be exactly [app] (found %s)" % sorted(vhosts))
for pm in perms:
    if pm.get("vhost") != "app":
        red("definitions-auth", "user %s has permissions on vhost %s: only app exists in the closed world" % (pm.get("user"), pm.get("vhost")))
TAGS = {"admin": ["administrator"], "app": [], "monitor": ["monitoring"]}
for u in users:
    if u.get("name") in TAGS and u.get("tags") != TAGS[u.get("name")]:
        red("definitions-auth", "user %s tags %s must be exactly %s" % (u.get("name"), u.get("tags"), TAGS[u.get("name")]))
if {p.get("name") for p in defs.get("policies", [])} != {"orders-work", "orders-dead"}:
    red("definitions-schema", "the policies must be exactly orders-work and orders-dead")
for u in users:
    if u.get("name") != "admin" and not [p for p in perms if p.get("user") == u.get("name")]:
        red("definitions-auth", "user %s has no permission entry (it would silently have none)" % u.get("name"))

# ---- alerts, metrics, runbook ---------------------------------------------------------------------
req = [l.strip() for l in rd("observability/required-metrics.txt").split("\n") if l.strip() and not l.startswith("#")]
if len(req) < 10:
    red("metrics", "required-metrics.txt has %d names (< 10)" % len(req))
for m in req:
    if not re.fullmatch(r"rabbitmq_[a-z0-9_]+", m):
        red("metrics", "bad metric name %r" % m)
rules = strip_hash(rd("observability/alerts/rabbitmq.rules.yml"))
tests_raw = rd("observability/alerts/rabbitmq.rules.test.yml")
tests = strip_hash(tests_raw)
rb = rd("observability/RUNBOOK.md")
for m in sorted(set(re.findall(r"\b(rabbitmq_[a-z0-9_]+)", rules)) - set(req)):
    red("alert-metric", "alert rules use %s, which is not in required-metrics.txt" % m)
alert_blocks = re.split(r"(?m)^\s*-\s*alert:\s*", rules)[1:]
if len(alert_blocks) < 6:
    red("alerts", "%d alerts (< 6)" % len(alert_blocks))
if "rule_files" not in tests or "rabbitmq.rules.yml" not in tests:
    red("alert-tested", "rabbitmq.rules.test.yml must list rule_files: rabbitmq.rules.yml")
# per alertname, the alert_rule_test cases (one-line flow `- {eval_time: .., alertname: A, exp_alerts: ..}` or block style, keys in any order; the same
# reading as db-mongo's alert_cases): `[]`/`[ ]` quiet, a `[` list or a block list under the key (a comment on the key line allowed) firing, anything
# else (key omitted, bare, null, ~) UNDECLARED: the rule tool reads those like `[]`, the module wants the case stated
def alert_cases(src):
    tl = []
    for x in src.splitlines():
        if x.strip() and not x.lstrip().startswith("#"):
            t = re.sub(r"(^|\s)#.*", "", x).strip()
            if t:
                tl.append((len(x) - len(x.lstrip()), t))
    found, i = [], 0
    while i < len(tl):
        if tl[i][1] != "alert_rule_test:" or i + 1 >= len(tl) or not re.match(r"-(\s|$)", tl[i + 1][1]):
            i += 1
            continue
        ii, k, items = tl[i + 1][0], i + 1, []
        while k < len(tl):
            ind, tx = tl[k]
            dash = re.match(r"-(\s|$)", tx) is not None
            if ind < ii or (ind == ii and not dash):
                break
            if ind == ii and dash:
                items.append([])
            items[-1].append(k)
            k += 1
        for it in items:
            first = tl[it[0]][1]
            m = re.match(r"-\s*", first)
            if first[m.end():].startswith("{"):
                mn, me = re.search(r"\balertname:\s*([A-Za-z0-9_]+)", first), re.search(r"\bexp_alerts:\s*(\[\s*\]|\[|[^,}\s]*)", first)
                if mn:
                    state = "undecl" if not me or not me.group(1).startswith("[") else ("quiet" if re.fullmatch(r"\[\s*\]", me.group(1)) else "fire")
                    found.append((mn.group(1), state))
                continue
            name, state, kc = None, "undecl", ii + m.end()
            for k2 in it:
                ind, tx = tl[k2]
                if k2 == it[0]:
                    tx, ind = first[m.end():], kc
                if ind != kc:
                    continue
                mn = re.fullmatch(r"alertname:\s*(\S+)", tx)
                if mn:
                    name = mn.group(1).strip("\"'")
                if tx.startswith("exp_alerts:"):
                    rest = tx[len("exp_alerts:"):].strip()
                    nxt = tl[k2 + 1] if k2 + 1 < len(tl) else (0, "")
                    if re.fullmatch(r"\[\s*\]", rest):
                        state = "quiet"
                    elif rest.startswith("["):
                        state = "fire"
                    elif rest == "" and re.match(r"-(\s|$)", nxt[1]) and nxt[0] >= kc:
                        state = "fire"
                    else:
                        state = "undecl"
            if name is not None:
                found.append((name, state))
        i = k
    return found


# ---- a strict YAML subset (block maps/lists, flow lists/maps, scalars); anything else raises (same reader as db-sqlserver)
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

# A firing entry for a name with NO rule gets its own finding ("exp_alerts names an alert with no rule"), never the severity-mismatch one.
# a FIRING exp_alerts entry must carry the rule's severity in exp_labels: a structured parse (any key order, any quoting, flow or block), one finding per entry
try:
    sev_ = {}
    for g_ in (yaml_load(rules).get("groups") or []):
        for r_ in (g_.get("rules") or []):
            if isinstance(r_, dict) and "alert" in r_:
                sev_[r_["alert"]] = (r_.get("labels") or {}).get("severity") if isinstance(r_.get("labels") or {}, dict) else None
    for t_ in (yaml_load(tests_raw).get("tests") or []):
        for c_ in ((t_ or {}).get("alert_rule_test") or []):
            ea_ = c_.get("exp_alerts") if isinstance(c_, dict) else None
            if not isinstance(ea_, list):
                continue
            for e_ in ea_:
                lb_ = e_.get("exp_labels") if isinstance(e_, dict) else None
                got_ = lb_.get("severity") if isinstance(lb_, dict) else None
                if c_.get("alertname") not in sev_:
                    red("alert-tested", "exp_alerts names an alert with no rule: %s" % c_.get("alertname"))
                    continue
                if got_ != sev_[c_.get("alertname")]:
                    red("alert-tested", "%s: a firing exp_alerts entry does not carry the rule's severity in exp_labels (%r, the rule says %r)" % (c_.get("alertname"), got_, sev_.get(c_.get("alertname"))))
except (YErr, AttributeError, TypeError, IndexError) as e_:
    red("alert-tested", "rabbitmq.rules(.test).yml is outside the supported YAML subset or malformed: %s" % e_)

case_state = {}
for an, kind in alert_cases(tests_raw):
    case_state.setdefault(an, {}).setdefault(kind, 0)
    case_state[an][kind] += 1
for blk in alert_blocks:
    a = blk.split("\n", 1)[0].strip()
    firing = case_state.get(a, {}).get("fire")
    quiet = case_state.get(a, {}).get("quiet")
    if case_state.get(a, {}).get("undecl"):
        red("alert-tested", "%s: %d promtool case(s) with no exp_alerts value in rabbitmq.rules.test.yml: add `exp_alerts: []` (a quiet case) or `exp_alerts: [...]` (a firing case)" % (a, case_state[a]["undecl"]))
    if not firing:
        red("alert-tested", "%s has no FIRING promtool case" % a)
    if not quiet:
        red("alert-tested", "%s has no QUIET promtool case (healthy input, exp_alerts: [])" % a)
    if not re.search(r"(?m)^##+\s+%s\s*$" % re.escape(a), rb):
        red("alert-runbook", "RUNBOOK.md has no section for %s" % a)
    if not re.search(r'runbook_url:\s*"RUNBOOK\.md#%s"' % re.escape(a), blk):
        red("alert-runbook", "%s lacks the annotation runbook_url: \"RUNBOOK.md#%s\"" % (a, a))
    ex = re.search(r"(?m)^\s*expr:\s*(.*)$", blk)
    expr = ex.group(1) if ex else ""
    if not expr:
        red("alerts", "%s has no expr" % a)
    if re.search(r"\bwithout\b", expr):
        red("alert-by", "%s aggregates `without`: name the labels with `by (job, ...)`" % a)
    for m in re.finditer(r"\b(sum|min|max|avg|count|group|quantile)\b(\s+by\s*\(([^)]*)\))?\s*\(", expr):
        labels = [x.strip() for x in (m.group(3) or "").split(",")]
        if "job" not in labels:
            red("alert-by", "%s: aggregation %s must keep `job` in its by-list so unrelated clusters are never pooled" % (a, m.group(1)))

# ---- docs, wiring ---------------------------------------------------------------------------------
readme = rd("README.md")
for h in () if "rabbitmq/README.md" in unusable else ("## Settings", "## Client contract", "## What is proven", "## What is NOT proven"):
    if h not in readme:
        red("docs", "README lacks the section %r" % h)
for phrase in () if "rabbitmq/README.md" in unusable else ("publisher confirms", "manual ack", "at-least-once", "idempotent", "dead-letter", "delivery-limit", "consumer_timeout", "memory alarm", "enforced", "client-side"):
    if phrase.lower() not in readme.lower():
        red("docs", "README must state %r" % phrase)
for k in () if "rabbitmq/README.md" in unusable else list(conf):
    if "`%s`" % k not in readme:
        red("docs", "README Settings table does not explain %s" % k)
for tok in ("auto_ack=True", "autoAck: true", "autoAck=true", "no_ack=True", "no-ack=true"):
    if tok in readme:
        red("consumer-examples", "README shows auto-ack (%s): the contract is manual ack" % tok)
mk = rd("Makefile")
for t in ("check-fast", "verify", "test", "up"):
    if not re.search(r"(?m)^%s:" % t, mk):
        red("make", "Makefile lacks target %s:" % t)
if not re.search(r"(?m)^\s+python3 -I \$\(SCRIPTS\)/rabbitmq_defs\.py fresh ", mk):
    red("make", "`make up` must compare secrets/definitions.json with the source (rabbitmq_defs.py fresh)")
gen = strip_hash(rd("bootstrap/gen-secrets.sh"))
for rx, why in ((r"(?m)^umask 077", "gen-secrets.sh must run with umask 077"), (r'chmod 700 "\$out"', "secrets dir must be 0700"),
                (r'chmod 600 "\$out"/\*', "secret files must be 0600")):
    if not re.search(rx, gen):
        red("secrets", why)
if re.search(r"chmod\s+(0?(644|755|777|664|666)|[ago]\+r)", gen):
    red("secrets", "gen-secrets.sh makes a secret group/world readable")
for f in ("rabbitmq-live.sh", "rabbitmq-verify.sh"):
    sh = slurp("scripts/" + f)
    if sh is None:
        continue
    sh = strip_hash(sh)
    if re.search(r"(^|\s)--password(\s|=)|guest:guest|RABBITMQ_DEFAULT_PASS", sh):
        red("secrets", "scripts/%s passes a password on the command line or env" % f)
probe_src = slurp("scripts/amqp_probe.py")
probe = strip_hash(probe_src or "")
for sc in ("plain-refused", "bad-auth", "acl", "publish", "drain", "poison", "blocked", "nack", "prefetch", "crash", "authz", "monitor", "reshape"):
    if '"%s"' % sc not in probe and "scripts/amqp_probe.py" not in unusable:
        red("live-wiring", "amqp_probe.py lacks the scenario %s" % sc)

# ---- the live lane's drills, client pin and probe discipline (text rules: honest drift, not a sandbox) ----


HEREDOC = re.compile(r"(?<!<)<<(?!<)(-?)[ \t]*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\2")


def strip_heredocs(text, unterminated=None):
    """The text with every heredoc BODY and its terminator line removed (the opener line stays, the line count is kept): `<<EOF`, `<<'EOF'`,
    `<<"EOF"`, `<<-EOF` (tabs before the terminator allowed). Not a here-string (`<<<`) and not an arithmetic shift (`$(( 1 << X ))`). A heredoc still open at the end of the text has swallowed everything after
    its opener: it is appended to `unterminated` as (delimiter, opening line) when the caller passes a list."""
    out, delim, tabs, opened = [], None, False, 0
    for no, ln in enumerate(text.split("\n"), 1):
        if delim is not None:
            if (ln.lstrip("\t") if tabs else ln) == delim:
                delim = None
            out.append("")
            continue
        out.append(ln)
        q, j, ar = "", 0, 0   # `ar`: parentheses still open of an arithmetic `((...))` / `$((...))` (a `<<` inside is a shift); the opener is looked for OUTSIDE quotes and comments (an Erlang `{<<"key">>, v}` in a '...' string is not a heredoc)
        while j < len(ln) and delim is None:
            c = ln[j]
            if q:
                j += 2 if (c == "\\" and q == '"') else 1
                q = "" if c == q else q
                continue
            if c == "\\":
                j += 2
                continue
            if c in "'\"":
                q = c
            elif c == "#" and (j == 0 or ln[j - 1] in " \t;&|("):
                break
            elif c == "(":
                if ar:
                    ar += 1
                elif ln.startswith("((", j):
                    ar, j = 2, j + 1
            elif c == ")" and ar:
                ar -= 1
            elif c == "<" and not ar:
                m = HEREDOC.match(ln, j)
                if m:
                    delim, tabs, opened = m.group(3), m.group(1) == "-", no
                    continue
            j += 1
    if delim is not None and unterminated is not None:
        unterminated.append((delim, opened))
    return "\n".join(out)


def sh_clean(text, unterminated=None):
    """Shell text with comments dropped and the CONTENT of '...' / "..." strings blanked (quotes kept), so an echo'd or quoted copy of a
    drill line can neither satisfy nor trip a rule that reads structure."""
    text, i = strip_heredocs(text, unterminated), 0
    out, n = [], len(text)
    while i < n:
        c = text[i]
        if c == "\\":
            out.append(text[i:i + 2])
            i += 2
        elif c == "#" and (i == 0 or text[i - 1] in " \t\n;&|("):
            while i < n and text[i] != "\n":
                i += 1
        elif c in "'\"":
            j = i + 1
            while j < n and text[j] != c:
                j += 2 if (c == '"' and text[j] == "\\") else 1
            out.append(c + "".join("\n" if ch == "\n" else "_" for ch in text[i + 1:j]) + c)   # newlines kept: a line number means the same before and after
            i = j + 1
        else:
            out.append(c)
            i += 1
    return "".join(out)


live_raw = slurp("scripts/rabbitmq-live.sh") or ""
live = strip_hash(live_raw)
unterm = []
lives = sh_clean(live_raw, unterm)
for dl, ln_no in unterm:
    red("live-wiring", "scripts/rabbitmq-live.sh: unterminated heredoc %s opened at line %d (everything after it is heredoc text)" % (dl, ln_no))
    unusable.add("scripts/rabbitmq-live.sh")
live_ok = "scripts/rabbitmq-live.sh" not in unusable   # the rules that read the live script run only on a script that could be read whole
if live_ok:
    if "RABBITMQ_LIVE_CLIENT_IMAGE" in live:
        red("pins", "rabbitmq-live.sh takes its client image from the environment: it must be the digest-pinned cli.* of image.lock")
    for key in ("cli.image", "cli.tag", "cli.digest"):
        if key not in live:
            red("pins", "rabbitmq-live.sh does not build the client image from %s in image.lock" % key)
    if "@sha256:" not in live:
        red("pins", "rabbitmq-live.sh no longer refuses a client image that is not pinned by digest")
    for tok, why in (("cl nack ", "the overflow nack drill"), ("cl prefetch ", "the prefetch drill"), ("cl crash ", "the consumer-crash / redelivery / dedup drill"),
                     ("cl authz ", "the app authorisation drill"), ("cl monitor ", "the monitor authorisation drill"), ("part_mutants()", "the policy live mutants"),
                     ("part_mutants_drills()", "the drill live mutants"), ("part_mutants_prefetch()", "the prefetch live mutants"), ("part_mutants_consumers()", "the consumer live mutants"), ("part_mutants_authz()", "the authorisation live mutants"),
                     ("import_definitions", "the restore of the declared definitions after a mutant"), ("expect_red", "the mutant/control bracket")):
        if tok not in live:
            red("live-wiring", "rabbitmq-live.sh no longer runs %s" % why)
    for tok, why in (("docker kill", "the restart drill (SIGKILL of the broker)"), ("plain-refused", "the plaintext-refused drill"), ("bad-auth", "the bad-credentials drill"),
                     (" acl ", "the least-privilege drill"), (" publish ", "the publisher-confirm drill"), (" poison ", "the poison/DLQ drill"),
                     (" blocked ", "the memory-alarm drill"), ("required-metrics.txt", "the metrics-contract drill")):
        if tok not in live:
            red("live-wiring", "rabbitmq-live.sh no longer runs %s" % why)


# ---- the live script must be able to RUN what it names: syntax (`bash -n`) and a call graph over its own d_* / part_* functions ----
if live_ok and live_raw:
    try:
        _np = subprocess.run([shutil.which("bash") or "/bin/bash", "-n"], input=live_raw, stdin=None, capture_output=True, text=True, timeout=20, env={"PATH": "/usr/bin:/bin"})
        if _np.returncode != 0:
            red("live-wiring", "scripts/rabbitmq-live.sh does not parse (bash -n): %s" % (_np.stderr.strip().splitlines() or ["?"])[0][:160])
    except (OSError, subprocess.SubprocessError):
        red("live-wiring", "scripts/rabbitmq-live.sh could not be syntax-checked: bash -n did not run")
    _defs = set(re.findall(r"(?m)^[ \t]*(?:function[ \t]+)?((?:d|part)_[A-Za-z0-9_]+)[ \t]*(?:\([ \t]*\))?\s*\{", lives))
    _refs = {}
    for _m in re.finditer(r"(?<![A-Za-z0-9_$])((?:d|part)_[A-Za-z0-9_]+)(?![A-Za-z0-9_])", lives):
        _line_start = lives.rfind("\n", 0, _m.start()) + 1
        _is_def = re.match(r"[ \t]*(?:function[ \t]+)?%s[ \t]*(?:\([ \t]*\))?\s*\{" % re.escape(_m.group(1)), lives[_line_start:]) is not None
        if not _is_def:
            _refs[_m.group(1)] = _refs.get(_m.group(1), 0) + 1
    for _n in sorted(set(_refs) - _defs):
        red("live-wiring", "rabbitmq-live.sh calls %s, which it does not define (a drill that cannot run)" % _n)
    for _n in sorted(_defs - set(_refs)):
        red("live-wiring", "rabbitmq-live.sh defines %s but never invokes it (a drill that never runs)" % _n)


def fn_body(text, name):
    """Body of `name() {` up to its matching `}`; the brace may sit on the next line."""
    m = re.search(r"(?m)^%s\(\)\s*\{" % re.escape(name), text)
    if not m:
        return None
    depth, i = 1, m.end()
    while i < len(text) and depth:
        depth += {"{": 1, "}": -1}.get(text[i], 0)
        i += 1
    return text[m.end():i - 1] if depth == 0 else None


def fn_source(raw, name):
    """The RAW source lines of `name() {` / `function name {` / `function name() {` .. its closing brace, or None. Braces are counted on sh_clean text (heredoc
    bodies, comments and the content of quotes blanked, newlines kept): a `}` or `'{'` in a string, comment or heredoc cannot move the end of the function.
    The same lines are then cut from the raw text, so the function runs as written."""
    lines = sh_clean(raw).split("\n")
    rawl = raw.split("\n")
    for i, l in enumerate(lines):
        if re.match(r"\s*(function\s+%s(\s*\(\s*\))?|%s\s*\(\s*\))\s*\{" % (re.escape(name), re.escape(name)), l):
            depth = 0
            for j in range(i, len(lines)):
                depth += lines[j].count("{") - lines[j].count("}")
                if depth <= 0:
                    return "\n".join(rawl[i:j + 1])
            return None
    return None


# inv() is judged by what it DOES, not by how its guards are spelled: run it under bash with a stub `rc` (the list calls) and read its exit status
INV_RUNS = (  # (what, queue out, queue rc, exchange out, exchange rc, must fail)
    ("the queue listing", "orders.work", 1, "orders.ex", 0, True),     # a failed read that still printed something
    ("the exchange listing", "orders.work", 0, "orders.ex", 1, True),
    ("the non-empty test", "", 0, "orders.ex", 0, True),               # an empty queue list that "succeeded"
    ("the non-empty test", "orders.work", 0, "", 0, True),
    ("the good read", "orders.work", 0, "orders.ex", 0, False),
)
INV_STUB = "rc() { case $1 in list_queues) printf '%s' \"$QV\"; return \"$QF\";; list_exchanges) printf '%s' \"$EV\"; return \"$EF\";; esac; return 99; }\n"
INV_TOOLS = ("sort", "uniq", "tr", "head", "tail", "cat", "cut", "wc", "grep", "sed")   # the only programs a body may use besides builtins and the stub; linked only when named
def _inv_timeout():
    """The 20 s default is the rule; RABBITMQ_CHECK_INV_TIMEOUT_S exists so the selftest can prove the timeout in a second. Anything but a number in (0, 600] is ignored."""
    try:
        v = float(os.environ.get("RABBITMQ_CHECK_INV_TIMEOUT_S", "20"))
    except ValueError:
        return 20.0
    return v if 0 < v <= 600 else 20.0   # inf and nan fail the comparison


INV_TIMEOUT_S = _inv_timeout()


def inv_behaviour(src):
    """(results, problem): results = [(what, must_fail, exit status)] of inv() under INV_RUNS; problem = a sentence when it could not be judged (it timed out,
    ran a program the check does not provide, or bash could not run it). The body runs with NO inherited environment, in a scratch directory that is its cwd
    and its whole PATH, in its own process group that is killed on timeout; an unknown command is a clean 127 that names itself."""
    scratch = tempfile.mkdtemp(prefix="rmqcheck-")
    try:
        bindir = os.path.join(scratch, "bin")
        os.mkdir(bindir)
        for tool in INV_TOOLS:
            real = shutil.which(tool)
            if real and re.search(r"(?<![\w./-])%s(?![\w-])" % tool, src):
                os.symlink(real, os.path.join(bindir, tool))
        nf = os.path.join(scratch, "not-found")
        script = "set -o pipefail\ncommand_not_found_handle() { printf '%s\\n' \"$1\" >> '" + nf + "'; return 127; }\n" + INV_STUB + src + "\n"
        for _, qv, qf, ev, ef, _ in INV_RUNS:
            script += "QV='%s' QF=%d EV='%s' EF=%d; inv >/dev/null 2>&1; echo $?\n" % (qv, qf, ev, ef)
        bash = shutil.which("bash") or "/bin/bash"
        try:
            proc = subprocess.Popen([bash, "-c", script], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, cwd=scratch,
                                    env={"PATH": bindir}, start_new_session=True)
        except OSError:
            return None, "inv() cannot be run: bash did not start"
        try:
            out, _ = proc.communicate(timeout=INV_TIMEOUT_S)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(proc.pid, signal.SIGKILL)   # the whole group: a background child of the body dies with it
            except OSError:
                pass
            proc.communicate()
            return None, "inv() timed out after %gs under the check's stub (a body that does not return)" % INV_TIMEOUT_S
        names = []
        if os.path.exists(nf):
            with open(nf) as fh:
                names = sorted({ln.strip() for ln in fh if ln.strip()})
        if names:
            return None, "inv() ran %s: the check only provides the stub `rc` and %s" % (", ".join("`%s`" % x for x in names), "/".join(INV_TOOLS))
        got = out.split()
        if len(got) != len(INV_RUNS) or not all(g.isdigit() for g in got):
            return None, "inv() cannot be run: it is not defined in rabbitmq-live.sh or does not run under bash with a stubbed `rc`"
        return [(run[0], run[5], int(g)) for run, g in zip(INV_RUNS, got)], None
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


def case_arms(text):
    """[(alternatives, body)] of every `case ... in ... esac` block: an arm ends at its `;;`, wherever the newlines fall."""
    arms = []
    for blk in re.finditer(r"(?s)\bcase\s+\S+\s+in\b(.*?)\besac\b", text):
        for arm in blk.group(1).split(";;"):
            m = re.match(r"\s*([^)\n]*)\)(.*)$", arm, re.S)
            if m:
                arms.append(([a.strip() for a in m.group(1).split("|")], m.group(2)))
    return arms


if live_ok:
    # the drills must be CALLED by part_drills, and each lane must be dispatched (and `all` must run the four live parts)
    pd = fn_body(lives, "part_drills")
    for dn in ("d_nack", "d_poison", "d_prefetch", "d_crash", "d_authz", "d_monitor"):
        if pd is None or not re.search(r'(?m)^\s*drill\s+"[^"]*"\s+%s\b' % dn, pd):
            red("live-wiring", "part_drills() does not run the drill %s" % dn)
    for lane, fnname in (("auth", "part_auth"), ("delivery", "part_delivery"), ("alarm", "part_alarm"), ("drills", "part_drills"), ("mutants", "part_mutants"),
                         ("mutants-drills", "part_mutants_drills"), ("mutants-prefetch", "part_mutants_prefetch"), ("mutants-consumers", "part_mutants_consumers"), ("mutants-authz", "part_mutants_authz")):
        if not any(lane in alts and re.search(r"\b%s\b" % fnname, body) for alts, body in case_arms(lives)):
            red("live-wiring", "rabbitmq-live.sh no longer dispatches the part %s to %s" % (lane, fnname))
    allm = [body for alts, body in case_arms(lives) if "all" in alts and "part_" in body]
    for fnname in ("part_auth", "part_delivery", "part_alarm", "part_drills"):
        if not allm or not re.search(r"\b%s\b" % fnname, allm[0]):
            red("live-wiring", "the `all` part no longer runs %s" % fnname)
    # each mutant lane must carry its mutants INSIDE its own function
    for fnname, toks in (("part_mutants_drills", ("d_nack", "d_poison")), ("part_mutants_prefetch", ("d_prefetch",)), ("part_mutants_consumers", ("d_crash",)), ("part_mutants_authz", ("d_authz", "d_monitor"))):
        body = fn_body(lives, fnname)
        for t in toks:
            if body is None or not re.search(r'expect_red\s+"[^"]*"\s+%s\b' % t, body):
                red("live-wiring", "%s() has no live mutant for %s" % (fnname, t))
    eb = fn_body(lives, "expect_red") or ""
    for v in ("before", "after"):
        if not re.search(r"\b%s=\$\(inv\)\s*\|\|" % v, eb):
            red("live-wiring", "expect_red() does not fail when the %s inventory read fails (two failed reads would compare equal)" % v)
    # each guard on its own (the queue read, the exchange read, the non-empty test): inv() is RUN with a stub for the list calls, so any spelling that
    # fails on a failed read and on an empty read passes, and removing any one guard lets one of the runs through
    isrc = fn_source(live_raw, "inv")
    res, problem = inv_behaviour(isrc) if isrc else (None, "inv() cannot be run: it is not defined in rabbitmq-live.sh or does not run under bash with a stubbed `rc`")
    if res is None:
        red("live-wiring", problem)
    else:
        said = set()   # two runs can share a label (the non-empty test): one finding per message
        for what, must_fail, st in res:
            msg = ("inv() must fail when a list read fails or comes back empty: %s is not guarded (inv returned 0)" % what if must_fail and st == 0 else
                   "inv() must succeed when both lists are read and non-empty (it returned %d)" % st if not must_fail and st != 0 else None)
            if msg and msg not in said:
                said.add(msg)
                red("live-wiring", msg)
    body = fn_body(lives, "part_mutants")
    for t, n in (("restore_defs", 5), ("restore_queue", 2)):
        if body is None or len(re.findall(r'expect_red\s+"[^"]*"\s+policy_ok\s+%s\b' % t, body)) < n:
            red("live-wiring", "part_mutants() has fewer than %d policy mutants restored by %s" % (n, t))
    # the live POLICY assertion must expect exactly what definitions.json declares for the work queue
    for q, d in work:
        for key in ("delivery-limit", "overflow", "dead-letter-exchange", "dead-letter-strategy"):
            if key in d and '{<<"%s">>, %s}' % (key, d[key]) not in live:
                red("live-policy", "rabbitmq-live.sh policy_ok does not expect {<<\"%s\">>, %s} for %s, as definitions.json declares" % (key, d[key], q.get("name")))

# probe discipline, decided on the AST of amqp_probe.py: a function that consumes needs a basic.qos on the channel somewhere in its call path
# (itself, a caller or a callee in the module); one that publishes needs confirms OR transactions likewise; the consume frame must leave no-ack at 0
PROBE_PATH = os.path.join(root, "scripts", "amqp_probe.py")
tree = None
if probe_src:   # None / "" : missing, unreadable or not UTF-8: slurp() already reported the one cause
    try:
        with warnings.catch_warnings(record=True) as caught:
            warnings.simplefilter("always")   # a warning of the probe (an invalid escape is an error in a later Python) is a finding with its line, never silence
            tree = ast.parse(probe_src, filename=PROBE_PATH)
        for w in caught:
            red("live-wiring", "scripts/amqp_probe.py:%s: %s" % (w.lineno, w.message))
    except (SyntaxError, ValueError, RecursionError, MemoryError) as e:
        red("live-wiring", "scripts/amqp_probe.py does not parse: %s" % e)
if tree is not None:
    top = {n.name: n for n in tree.body if isinstance(n, ast.FunctionDef)}

    def uses(fn, attrs):
        return any(isinstance(c, ast.Call) and isinstance(c.func, ast.Attribute) and c.func.attr in attrs for c in ast.walk(fn))

    refs = {n: {x.id for x in ast.walk(f) if isinstance(x, ast.Name) and x.id in top and x.id != n} |
            {x.func.attr for x in ast.walk(f) if isinstance(x, ast.Call) and isinstance(x.func, ast.Attribute) and x.func.attr in top and x.func.attr != n}
            for n, f in top.items()}

    def closure(start, edges):
        seen, todo = {start}, [start]
        while todo:
            for m in edges.get(todo.pop(), ()):
                if m not in seen:
                    seen.add(m)
                    todo.append(m)
        return seen

    callers = {n: {m for m, r in refs.items() if n in r} for n in top}
    for n, f in top.items():
        path = closure(n, refs) | closure(n, callers)
        if uses(f, {"consume"}) and not any(uses(top[m], {"qos"}) for m in path):
            red("consumer-prefetch", "amqp_probe.py %s consumes and no function on its call path sets basic.qos (an unbounded prefetch)" % n)
        if uses(f, {"publish"}) and not any(uses(top[m], {"confirm_select", "tx_select"}) for m in path):
            red("publisher-confirms", "amqp_probe.py %s publishes and no function on its call path turns on confirms or transactions" % n)
    noack = None
    for cls in (n for n in tree.body if isinstance(n, ast.ClassDef)):
        for meth in (m for m in cls.body if isinstance(m, ast.FunctionDef) and m.name == "consume"):
            for c in (x for x in ast.walk(meth) if isinstance(x, ast.Call) and isinstance(x.func, ast.Attribute) and x.func.attr == "method"):
                ops, stack = [], [c.args[-1]] if c.args else []
                while stack:       # flatten the `a + b + c` chain of the method arguments
                    e = stack.pop()
                    if isinstance(e, ast.BinOp) and isinstance(e.op, ast.Add):
                        stack += [e.right, e.left]
                    else:
                        ops.append(e)
                bits = [o.value for o in ops if isinstance(o, ast.Constant) and isinstance(o.value, bytes) and len(o.value) == 1]
                if len(c.args) >= 3 and isinstance(c.args[1], ast.Constant) and c.args[1].value == 60 and isinstance(c.args[2], ast.Constant) and c.args[2].value == 20 and len(bits) == 1:
                    noack = bits[0][0]
    if noack is None or noack & 0x02:
        red("consumer-ack", "amqp_probe.py Conn.consume must send the basic.consume bits octet with no-ack = 0 (manual ack); found %s" % ("none" if noack is None else hex(noack)))
if manifest:
    try:
        mj = json.load(open(os.path.join(root, "module.json")))
        u = (mj.get("units") or [{}])[0]
        if mj.get("id") != "broker-rabbitmq" or u.get("id") != "rabbitmq" or u.get("kind") != "broker" or u.get("language") != "rabbitmq" or u.get("path") != "rabbitmq":
            red("manifest", "module.json must carry id broker-rabbitmq and one unit rabbitmq (broker/rabbitmq, path rabbitmq)")
    except (OSError, ValueError) as e:
        red("manifest", "module.json: %s" % e)

print("\n".join(out))
sys.exit(1 if out else 0)
