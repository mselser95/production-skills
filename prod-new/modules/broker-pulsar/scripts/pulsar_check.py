#!/usr/bin/env python3
"""pulsar_check.py - the static rules of the broker-pulsar module (called by scripts/pulsar-check.sh).

Hermetic: no docker, no network. Prints `RED <rule>: <why>` per violation and `pulsar-check: FAIL <n>`; exit 1 when n > 0.
Trust model: guards against MISTAKES in the module's own files (a loosened pin, a superuser app role, a namespace with no
backlog quota), not against an adversary editing the gate. Every rule has a mutation in scripts/tests/pulsar-selftest.sh.
Usage: python3 -I pulsar_check.py <module-dir> [--manifest]
"""
import datetime
import json
import os
import re
import sys

import yaml

reds = []


def red(rule, why):
    reds.append((rule, why))
    print(f"RED {rule}: {why}")


def read(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return fh.read()
    except OSError:
        red("files", f"{os.path.relpath(path, ROOT)} missing")
        return ""


def kv(text):
    out = {}
    for line in text.splitlines():
        m = re.match(r"^([A-Za-z0-9_./-]+)\s*=\s*(.*?)\s*$", line)
        if m and not line.lstrip().startswith("#"):
            out[m.group(1)] = m.group(2)
    return out


ROOT = os.path.abspath(sys.argv[1])
MANIFEST = "--manifest" in sys.argv[2:]
U = os.path.join(ROOT, "pulsar")
S = os.path.join(ROOT, "scripts")

# --- pins --------------------------------------------------------------------------------------------------------
lock_text = read(os.path.join(U, "image.lock"))
lock = kv(lock_text)
for k in ("pulsar", "prometheus"):
    img, tag, dg = lock.get(f"{k}.image", ""), lock.get(f"{k}.tag", ""), lock.get(f"{k}.digest", "")
    if not img or not tag:
        red("pins", f"{k}: image or tag missing in image.lock")
        continue
    if tag == "latest":
        red("pins", f"{k}: tag is latest")
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", dg):
        red("pins", f"{k}: digest is not a full sha256 index digest")
for arch in ("linux/amd64", "linux/arm64"):
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", lock.get(f"pulsar.digest.{arch}", "")):
        red("pins", f"pulsar: per-platform digest {arch} missing")
try:
    age = (datetime.datetime.now(datetime.timezone.utc).date() - datetime.date.fromisoformat(lock.get("verified_utc", ""))).days
    if age > 365:
        red("pins-stale", f"image.lock verified_utc is {age} days old (limit 365): re-resolve and re-run scripts/pulsar-live.sh")
except ValueError:
    red("pins-stale", "image.lock verified_utc missing or not an ISO date")

# --- compose -----------------------------------------------------------------------------------------------------
compose_text = read(os.path.join(U, "compose.yml"))
try:
    compose = yaml.safe_load(compose_text) or {}
except yaml.YAMLError as e:
    compose = {}
    red("compose", f"compose.yml does not parse: {e}")
svc = (compose.get("services") or {}).get("pulsar") or {}
want_ref = f"{lock.get('pulsar.image', '?')}:{lock.get('pulsar.tag', '?')}@{lock.get('pulsar.digest', '?')}"
if svc.get("image") != want_ref:
    red("compose-ref", f"compose image {svc.get('image')} is not the locked {want_ref}")
for p in svc.get("ports") or []:
    if not str(p).startswith("127.0.0.1:"):
        red("compose-bind", f"port {p} is not bound to 127.0.0.1")
if svc.get("read_only") is not True:
    red("compose-hardening", "read_only: true missing")
if "ALL" not in (svc.get("cap_drop") or []):
    red("compose-hardening", "cap_drop: [ALL] missing")
if "no-new-privileges:true" not in (svc.get("security_opt") or []):
    red("compose-hardening", "security_opt no-new-privileges:true missing")
if not any(k in svc for k in ("cpus", "mem_limit")):
    red("compose-hardening", "no cpus / mem_limit")
if not svc.get("healthcheck"):
    red("compose-health", "no healthcheck")
elif "Authorization" not in json.dumps(svc["healthcheck"]):
    red("compose-health", "the healthcheck is not an authenticated call (a TCP probe passes before the metadata is loaded)")
env = json.dumps(svc.get("environment") or {})
if re.search(r"(?i)token|secret|password", env):
    red("compose-secrets", "a token/secret/password is passed through environment: use `secrets:`")
if "pulsar_admin_token" in compose.get("secrets", {}) and len([s for s in compose.get("services", {})]) > 1:
    red("compose-secrets", "the admin token is mounted in a stack with other services: keep the superuser secret in the broker only")

# --- conf: authn / authz -----------------------------------------------------------------------------------------
conf_text = read(os.path.join(U, "conf", "standalone.conf"))
conf = kv(conf_text)
if conf.get("authenticationEnabled") != "true":
    red("conf-authn", "authenticationEnabled must be true")
if conf.get("authenticationProviders") != "org.apache.pulsar.broker.authentication.AuthenticationProviderToken":
    red("conf-authn", "authenticationProviders must be the token provider")
if conf.get("authorizationEnabled") != "true":
    red("conf-authz", "authorizationEnabled must be true")
if conf.get("anonymousUserRole", ""):
    red("conf-anon", "anonymousUserRole is set: an unauthenticated client would act as that role")
if not conf.get("tokenSecretKey", "").startswith("file://"):
    red("conf-key", "tokenSecretKey must be a file:// secret, never an inline key")
if conf.get("authenticateMetricsEndpoint") != "true":
    red("conf-metrics-auth", "authenticateMetricsEndpoint must be true (the 4.2.5 default is false: /metrics/ would be open)")
if conf.get("allowAutoTopicCreation") != "false":
    red("conf-autocreate", "allowAutoTopicCreation must be false: topics come from the admin step")
if conf.get("isAllowAutoUpdateSchemaEnabled") != "false":
    red("conf-schema", "isAllowAutoUpdateSchemaEnabled must be false: a schema change is a reviewed admin step")
if conf.get("brokerDeleteInactiveTopicsEnabled") != "false":
    red("conf-inactive", "brokerDeleteInactiveTopicsEnabled must be false: provisioned topics must not be garbage-collected")
supers = [r for r in conf.get("superUserRoles", "").split(",") if r]
if set(supers) != {"bootstrap-admin", "broker-internal"}:
    red("conf-superusers", f"superUserRoles must be exactly bootstrap-admin and broker-internal, got {supers}")
if not conf.get("brokerClientAuthenticationParameters", "").startswith("file://"):
    red("conf-broker-client", "brokerClientAuthenticationParameters must reference a file secret")

# --- the namespace spec ------------------------------------------------------------------------------------------
spec_text = read(os.path.join(U, "namespaces", "namespaces.json"))
try:
    spec = json.loads(spec_text or "{}")
except ValueError as e:
    spec = {}
    red("spec", f"namespaces.json does not parse: {e}")
VALID_POLICIES = {"producer_request_hold", "producer_exception", "consumer_backlog_eviction"}
BAD_COMPAT = {"ALWAYS_COMPATIBLE", "UNDEFINED"}


def to_mb(v):
    m = re.fullmatch(r"(\d+)([MG])", str(v))
    return int(m.group(1)) * (1024 if m.group(2) == "G" else 1) if m else None


tenants = {t.get("name") for t in spec.get("tenants", [])}
if not spec.get("namespaces"):
    red("spec", "no namespaces declared")
for ns in spec.get("namespaces", []):
    n = ns.get("name", "?")
    if n.split("/")[0] not in tenants:
        red("spec-tenant", f"{n}: tenant is not declared in tenants")
    ret = ns.get("retention") or {}
    if not (re.fullmatch(r"\d+[mhd]", str(ret.get("time", ""))) and to_mb(ret.get("size")) is not None):
        red("spec-retention", f"{n}: retention needs an explicit time (e.g. 24h) and size (e.g. 4G)")
    bq = ns.get("backlog_quota") or {}
    if to_mb(bq.get("size")) is None or not isinstance(bq.get("age_seconds"), int) or bq.get("age_seconds", 0) <= 0:
        red("spec-backlog", f"{n}: backlog_quota needs an explicit size and age_seconds")
    if bq.get("policy") not in VALID_POLICIES:
        red("spec-backlog-policy", f"{n}: backlog_quota.policy must be one of {sorted(VALID_POLICIES)}")
    if to_mb(bq.get("size")) is not None and to_mb(ret.get("size")) is not None and to_mb(bq["size"]) > to_mb(ret["size"]):
        red("spec-backlog-vs-retention", f"{n}: backlog quota size exceeds retention size (the broker refuses it)")
    if not isinstance(ns.get("message_ttl_seconds"), int) or ns.get("message_ttl_seconds", 0) <= 0:
        red("spec-ttl", f"{n}: message_ttl_seconds must be an explicit positive integer")
    sc = ns.get("schema") or {}
    if sc.get("validation_enforce") is not True or sc.get("auto_update") is not False or sc.get("compatibility") in BAD_COMPAT or not sc.get("compatibility"):
        red("spec-schema", f"{n}: schema needs validation_enforce true, auto_update false and a real compatibility strategy")
    perms = ns.get("permissions") or {}
    if not perms:
        red("spec-perms", f"{n}: no role is granted anything")
    for role, actions in perms.items():
        if role in supers:
            red("spec-superuser-app", f"{n}: app role {role} is a superuser")
        if not actions or not set(actions) <= {"produce", "consume"}:
            red("spec-perms", f"{n}: role {role} actions must be a non-empty subset of produce/consume, got {actions}")
    topics = {t.get("name"): t for t in ns.get("topics", [])}
    for tname, t in topics.items():
        if not t.get("schema_file") or not os.path.isfile(os.path.join(U, str(t.get("schema_file")))):
            red("spec-schema-file", f"{n}/{tname}: schema_file missing or not a file under pulsar/")
    both = [r for r, a in perms.items() if {"produce", "consume"} <= set(a)]
    dl = ns.get("dead_letter")
    if both and not dl:
        red("spec-dlq", f"{n}: role(s) {both} produce and consume but no dead_letter is declared")
    if dl:
        for key in ("source", "dlq", "retry"):
            if dl.get(key) not in topics:
                red("spec-dlq", f"{n}: dead_letter.{key} {dl.get(key)!r} is not a declared topic (clients cannot create topics)")
        if not (isinstance(dl.get("max_redeliver_count"), int) and 1 <= dl["max_redeliver_count"] <= 10):
            red("spec-dlq", f"{n}: dead_letter.max_redeliver_count must be an integer in 1..10")
        if not (isinstance(dl.get("retry_delay_seconds"), int) and dl["retry_delay_seconds"] >= 1):
            red("spec-dlq", f"{n}: dead_letter.retry_delay_seconds must be an integer >= 1")

# --- consumer proof ----------------------------------------------------------------------------------------------
probe = read(os.path.join(U, "probe", "DlqProbe.java"))
for needle in ("deadLetterPolicy", "maxRedeliverCount", "negativeAcknowledge", "reconsumeLater", "enableRetry"):
    if needle not in probe:
        red("probe", f"DlqProbe.java no longer exercises {needle}")
# --- secrets hygiene ---------------------------------------------------------------------------------------------
sec_dir = os.path.join(U, "secrets")
if os.path.isdir(sec_dir):
    for f in sorted(os.listdir(sec_dir)):
        if f != ".gitignore" and not f.endswith(".example"):
            red("secrets", f"pulsar/secrets/{f} is a generated secret and must not ship in the module")
    gi = read(os.path.join(sec_dir, ".gitignore")).split()
    if "*" not in gi:
        red("secrets", "pulsar/secrets/.gitignore must ignore everything (`*`)")
for dirpath, _dirs, files in os.walk(ROOT):
    for f in files:
        full = os.path.join(dirpath, f)
        try:
            body = open(full, encoding="utf-8").read()
        except (OSError, UnicodeDecodeError):
            continue
        if re.search(r"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.", body) or re.search(r"(?i)(authParams|credentials|token)\s*[:=]\s*(token:)?eyJ", body):
            red("secrets", f"{os.path.relpath(full, ROOT)} carries a JWT-shaped literal")
# a credential on an argv or in an environment is readable by every process listing and by `docker inspect`: curl takes the
# header from a config on stdin (`-K -`), never `-H`; no docker exec/run -e <secret>; no pulsar-admin --auth-params token.
CRED_ARGV = re.compile(r"curl[^\n|]*(?:\s-H|\s--header)[\s=]*[\"']?[\"']?Authorization|(?:docker|dx)[^\n|]*\s-e\s+(?!\w*_FILE=)\w*(?:TOKEN|PASS|SECRET|KEY)\w*=|--auth-params\s+\S*token:|--password(?:\s|=)")
for dirpath, dirs, files in os.walk(ROOT):
    dirs[:] = [d for d in dirs if d not in (".git", "tests")]
    for f in files:
        if f in ("pulsar_check.py",):
            continue
        full = os.path.join(dirpath, f)
        try:
            body = open(full, encoding="utf-8").read()
        except (OSError, UnicodeDecodeError):
            continue
        for i, line in enumerate(body.splitlines(), 1):
            if CRED_ARGV.search(line):
                red("cred-argv", f"{os.path.relpath(full, ROOT)}:{i} puts a credential on an argv or in an environment (use curl -K - with the header on stdin)")
init = read(os.path.join(U, "bootstrap", "init.sh"))
if "tokens create " in init.replace("tokens create-secret-key", "") and "--expiry-time" not in init:
    red("tokens-expiry", "bootstrap/init.sh mints tokens without --expiry-time")
if re.search(r"bootstrap-admin|broker-internal", init) is None:
    red("tokens-roles", "bootstrap/init.sh does not mint the admin-step and broker roles")
if re.search(r"app-roles", init) is None:
    red("tokens-roles", "bootstrap/init.sh does not mint one token per app role from the spec")
try:
    jobs = (yaml.safe_load(read(os.path.join(U, "observability", "prometheus-scrape.yml"))) or {}).get("scrape_configs", [])
except yaml.YAMLError:
    jobs = []
job = next((j for j in jobs if j.get("job_name") == "pulsar"), {})
auth = job.get("authorization") or {}
if not auth.get("credentials_file") or "credentials" in auth:
    red("scrape-auth", "the pulsar scrape job must authenticate with authorization.credentials_file (never an inline credential)")
if job.get("metrics_path") != "/metrics/":
    red("scrape-auth", "the pulsar scrape job must use metrics_path /metrics/ (with the trailing slash: /metrics answers 301)")

# --- alerts, tests, runbook, metrics -----------------------------------------------------------------------------
rules_text = read(os.path.join(U, "observability", "alerts", "pulsar.rules.yml"))
tests_text = read(os.path.join(U, "observability", "alerts", "pulsar.rules.test.yml"))
runbook = read(os.path.join(U, "observability", "RUNBOOK.md"))
metrics_file = read(os.path.join(U, "observability", "required-metrics.txt"))
required = {l.strip() for l in metrics_file.splitlines() if l.strip() and not l.startswith("#")}
try:
    alerts = [r for g in (yaml.safe_load(rules_text) or {}).get("groups", []) for r in g.get("rules", [])]
except yaml.YAMLError:
    alerts = []
    red("alerts", "pulsar.rules.yml does not parse")
if not 3 <= len(alerts) <= 8:
    red("alerts", f"{len(alerts)} alert rules (want 3 to 8)")
for a in alerts:
    name = a.get("alert", "?")
    if (a.get("labels") or {}).get("severity") not in ("page", "ticket"):
        red("alerts-severity", f"{name}: severity label must be page or ticket")
    if not (a.get("annotations") or {}).get("summary"):
        red("alerts-annotations", f"{name}: summary annotation missing")
    if (a.get("annotations") or {}).get("runbook_url") != f"RUNBOOK.md#{name}":
        red("alerts-runbook", f"{name}: runbook_url must be RUNBOOK.md#{name}")
    if not re.search(rf"^## {re.escape(name)}$", runbook, re.M):
        red("alerts-runbook", f"{name}: no `## {name}` section in RUNBOOK.md")
    if name not in tests_text:
        red("alerts-tests", f"{name}: no promtool test case names this alert")
    for m in re.findall(r"\b(pulsar_[a-z_]+)", a.get("expr", "")):
        if m not in required:
            red("alerts-metrics", f"{name}: metric {m} is not in required-metrics.txt (so the live lane never proves it exists)")
if "exp_alerts: []" not in tests_text:
    red("alerts-tests", "no quiet case (exp_alerts: []) in pulsar.rules.test.yml")
if not re.search(r"alertname:\s*\w+,\s*exp_alerts:\s*\[\{", tests_text):
    red("alerts-tests", "no firing case in pulsar.rules.test.yml")

# --- Makefile, README, shell hygiene, live lane --------------------------------------------------------------------
mk = read(os.path.join(U, "Makefile"))
for tgt in ("check-fast", "test", "verify"):
    if not re.search(rf"^{tgt}:", mk, re.M):
        red("makefile", f"target {tgt} missing")
# verify is what the CI leg runs (budget: well under two minutes): the live run is its own target, never part of verify
vm = re.search(r"^verify:([^\n]*)\n((?:\t[^\n]*\n|[ \t]*\n)*)", mk, re.M)
if vm and re.search(r"live", vm.group(0)):
    red("verify-live", "Makefile: verify runs the live lane (pulsar-live.sh): it takes minutes; keep it in its own `live` target")
lm = re.search(r"^live:[^\n]*\n((?:\t[^\n]*\n|[ \t]*\n)*)", mk, re.M)
if not lm or "pulsar-live.sh" not in lm.group(1):
    red("verify-live", "Makefile: no `live` target runs scripts/pulsar-live.sh: the live lane must stay one explicit command")
readme = read(os.path.join(U, "README.md"))
if not re.search(r"^## What this does not do$", readme, re.M):
    red("readme", "README.md has no `## What this does not do` section")
for needle in ("Retention, backlog, TTL", "Schema registry", "dead letter", "superUserRoles"):
    if needle.lower() not in readme.lower():
        red("readme", f"README.md does not cover: {needle}")
for d in (S, os.path.join(U, "bootstrap")):
    for f in sorted(os.listdir(d)) if os.path.isdir(d) else []:
        if f.endswith(".sh"):
            body = read(os.path.join(d, f))
            if not re.search(r"^set -[a-z]*u[a-z]*", body, re.M):
                red("shell", f"{os.path.relpath(os.path.join(d, f), ROOT)} has no `set -u`")
live = read(os.path.join(S, "pulsar-live.sh"))
if re.search(r"docker\s+(system|container|image|volume|network)\s+prune", live):
    red("live-cleanup", "pulsar-live.sh prunes: it must remove its own container by id only")
if 'docker rm -f -v "$cid"' not in live:
    red("live-cleanup", 'pulsar-live.sh must remove its container with `docker rm -f -v "$cid"`')
if re.search(r"docker\s+rm\b[^\n]*(\$P\b|pspulsar|--filter)", live):
    red("live-cleanup", "pulsar-live.sh removes a container by name or filter")
for needle in ("DlqProbe.java", "required-metrics.txt", "bootstrap/apply.sh"):
    if needle not in live:
        red("live-coverage", f"pulsar-live.sh no longer exercises {needle}")

# --- manifest (module tree only) -----------------------------------------------------------------------------------
if MANIFEST:
    try:
        m = json.loads(read(os.path.join(ROOT, "module.json")))
    except ValueError:
        m = {}
        red("manifest", "module.json does not parse")
    if m.get("id") != "broker-pulsar":
        red("manifest", "id must be broker-pulsar")
    if m.get("placement") != {"pulsar/**": "root", "scripts/**": "root"}:
        red("manifest", "placement must be pulsar/** and scripts/** to root")
    if m.get("units") != [{"id": "pulsar", "kind": "broker", "language": "pulsar", "path": "pulsar"}]:
        red("manifest", "units must be the single broker unit `pulsar`")
    if m.get("unit_kind") != "broker":
        red("manifest", "unit_kind must be broker")

print(f"pulsar-check: FAIL {len(reds)}")
sys.exit(1 if reds else 0)
