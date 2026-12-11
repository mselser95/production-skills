#!/usr/bin/env bash
# nats-check.sh - hermetic static gate for the broker-nats module. No docker, no network,
# two processes (this shell + one python3 for the JSON/alert rules). Seconds.
# Usage: bash scripts/nats-check.sh [--manifest] [module-dir]   (default: the directory above scripts/)
# --manifest: also require and validate module.json (module tree only: the assembler never places it; the Makefile does not pass it).
# Prints `RED <rule>: <why>` per violation and `nats-check: FAIL <n>`; exit 1 when n > 0.
# Trust model: guards against MISTAKES in the module's own files (a loosened pin, a
# widened bind, a durable stream without limits), not against an adversary editing the gate.
set -uo pipefail
manifest=""; dir=""
for a in "$@"; do if [ "$a" = "--manifest" ]; then manifest=1; else dir=$a; fi; done
root=$(cd "${dir:-$(dirname "${BASH_SOURCE[0]}")/..}" && pwd)
n="$root/nats"
fails=0
red() { echo "RED $1: $2"; fails=$((fails+1)); }
# need/forbid only QUEUE a rule (no fork); one python process evaluates the queue at the end.
rules=""
US=$'\x1f'
need() { rules+="N${US}$1${US}$2${US}$3${US}$4"$'\n'; }       # need <rule> <file> <ERE> <why>
forbid() { rules+="F${US}$1${US}$2${US}$3${US}$4"$'\n'; }     # forbid <rule> <file> <ERE> <why>
# image.lock keys live in variables L_<key with non-alnum -> _> (bash 3.2 has no associative arrays)
lkey() { local k=${1//[^A-Za-z0-9]/_}; printf 'L_%s' "$k"; }
LG() { local v; v=$(lkey "$1"); printf '%s' "${!v-}"; }
if [ -f "$n/image.lock" ]; then
  while IFS= read -r line; do
    [[ "$line" =~ ^([A-Za-z0-9_./-]+)[[:space:]]*=[[:space:]]*(.*)$ ]] && printf -v "$(lkey "${BASH_REMATCH[1]}")" '%s' "${BASH_REMATCH[2]}"
  done < "$n/image.lock"
fi
lock() { LG "$1"; }

# --- pins -------------------------------------------------------------------------------
[ -f "$n/image.lock" ] || red pins "image.lock missing"
for k in server exporter cli prometheus; do
  img=$(LG "$k.image"); tag=$(LG "$k.tag"); dg=$(LG "$k.digest")
  [ -n "$img" ] && [ -n "$tag" ] || { red pins "$k: image or tag missing in image.lock"; continue; }
  [ "$tag" = latest ] && red pins "$k: tag is latest"
  [[ "$dg" =~ ^sha256:[0-9a-f]{64}$ ]] || red pins "$k: digest missing or malformed ('$dg')"
done
[ "$(LG "server.version")" = "2.15.3" ] || red pins "server.version must be 2.15.3 (the researched, >= 7 day old release)"
[[ "$(LG "server.tag")" == "$(LG "server.version")"* ]] || red pins "server.tag does not match server.version"
rel=$(LG "server.release_utc"); ver=$(LG "verified_utc")
if [[ "$rel" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && "$ver" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
  # YYYY-MM-DD compares as text; 7 days = at least one week of calendar difference, checked
  # by the python block below (needs date arithmetic).
  :
else red pins "server.release_utc / verified_utc missing or not YYYY-MM-DD"; fi
for k in server exporter; do
  ref="$(LG "$k.image"):$(LG "$k.tag")@$(LG "$k.digest")"
  f=compose.yml; [ $k = exporter ] && f=compose.observability.yml
  grep -Fq -- "image: $ref" "$n/$f" 2>/dev/null || red compose-lock "$f does not reference $ref"
done
grep -REq -- ':latest([[:space:]]|$)' "$n/compose.yml" "$n/compose.observability.yml" 2>/dev/null && red pins "a compose image uses :latest"

# --- compose hardening -------------------------------------------------------------------
c="$n/compose.yml"
need hardening "$c" '^[[:space:]]+user: "\$\{NATS_UID:-10001\}:\$\{NATS_GID:-10001\}"' 'server must run as NATS_UID:NATS_GID (non-root; the owner of the 0600 secrets)'
need hardening "$c" '^[[:space:]]+read_only: true' 'read-only root filesystem'
need hardening "$c" 'cap_drop: \[ALL\]' 'cap_drop ALL'
need hardening "$c" 'no-new-privileges:true' 'no-new-privileges'
need hardening "$c" 'pids_limit:' 'pids limit'
need hardening "$c" 'mem_limit:' 'memory limit'
need hardening "$n/compose.observability.yml" '^[[:space:]]+user: "10001:10001"' 'exporter must run non-root'
need hardening "$n/compose.observability.yml" 'cap_drop: \[ALL\]' 'exporter cap_drop ALL'
need hardening "$n/compose.observability.yml" 'network_mode: "service:nats"' 'exporter must share the server netns (monitoring stays on loopback)'

# --- server.conf -------------------------------------------------------------------------
s="$n/conf/server.conf"
need durability "$s" '^[[:space:]]*sync_interval:[[:space:]]*always[[:space:]]*(#.*)?$' 'jetstream sync_interval must be always (Jepsen NATS 2.12.1)'
need auth "$s" '^[[:space:]]*system_account:[[:space:]]*SYS[[:space:]]*$' 'a separate SYS system account'
need auth "$s" '^[[:space:]]*include[[:space:]]+\./auth\.conf' 'accounts come from the rendered auth.conf'
need exposure "$s" '^[[:space:]]*http:[[:space:]]*127\.0\.0\.1:8222' 'monitoring must bind to loopback'
need limits "$s" '^[[:space:]]*max_payload:' 'max_payload'
need limits "$s" '^[[:space:]]*max_connections:' 'max_connections'
need limits "$s" '^[[:space:]]*write_deadline:' 'write_deadline (slow consumer cut-off)'
need limits "$s" '^[[:space:]]*max_file_store:' 'jetstream max_file_store'
need durability "$s" '^[[:space:]]*jetstream[[:space:]]*\{' 'jetstream block'
forbid auth "$s" '^[[:space:]]*(no_auth_user|allow_non_tls)' 'anonymous / plaintext escape hatch'
forbid auth "$s" '^[[:space:]]*(user|password|token):' 'credentials in the server config'

# --- secrets -----------------------------------------------------------------------------
a="$n/secrets/auth.example.conf"
need auth "$a" 'APP[[:space:]]*\{' 'APP account'
need auth "$a" 'SYS[[:space:]]*\{' 'SYS account'
need auth "$a" 'jetstream:[[:space:]]*enabled' 'jetstream enabled on APP'
forbid auth "$a" '^[[:space:]]*(no_auth_user)' 'anonymous user'
for f in "$n/.gitignore" "$n/secrets/.gitignore"; do
  need secrets "$f" 'secrets|\*' "secrets must be ignored"
done
for f in "$n"/secrets/*; do
  [ -e "$f" ] || continue
  case $(basename "$f") in auth.example.conf) ;; *) red secrets "unexpected file in secrets/: $(basename "$f")";; esac
done
[ -e "$n/.env" ] && red secrets ".env committed"
# Key material anywhere under nats/ (not the gate's own patterns): PEM blocks, NKey seeds.
if grep -rEIq -- '-----BEGIN [A-Z ]*PRIVATE KEY|\bS[UAON][A-Z2-7]{54,}\b' "$n" 2>/dev/null; then red secrets "private key or NKey seed in tree"; fi

# A credential in a process environment or on an argv shows in `ps`, /proc/<pid>/environ and `docker inspect`. natscli reads a
# context FILE (NATS_CONTEXT + a 0600 <XDG_CONFIG_HOME>/nats/context/<name>.json): no NATS_PASSWORD / NATS_TOKEN, no --password /
# --token / --user user:pw on a command line, no docker -e of a secret. The gate's own files are not scanned.
while IFS= read -r h; do
  red secrets "a credential in an environment or on an argv: ${h:0:110} (use a natscli context file)"
done < <(grep -rEIn --exclude-dir=.git --exclude-dir=tests --exclude=nats-check.sh -e 'NATS_PASSWORD|NATS_TOKEN|NATS_USER_PASSWORD|(nats|natscli)[^|;&]*[[:space:]]--(password|token)([[:space:]=]|$)|docker[[:space:]]+(exec|run)[^|;&]*[[:space:]]-e[[:space:]]+[A-Za-z_]*(PASS|SECRET|TOKEN|KEY)[A-Za-z_]*(=|[[:space:]])' "$n" "$root/scripts" 2>/dev/null | grep -v '_FILE=' | sed "s|^$root/||")

g="$n/bootstrap/gen-auth.sh"
need secrets "$g" '^umask 077' 'gen-auth.sh must run with umask 077'
need secrets "$g" 'chmod 700 "\$out"' 'secrets dir must be 0700'
need secrets "$g" 'chmod 600 "\$out/auth\.conf"' 'auth.conf must be 0600 (bcrypt hashes are crackable offline)'
forbid secrets "$g" 'chmod[[:space:]]+(0?(644|755|777|664|666|a\+r|o\+r|go\+r))' 'gen-auth.sh makes a secret group/world readable'

# --- docs and wiring ---------------------------------------------------------------------
r="$n/README.md"
need docs "$r" '[Nn]o JetStream stream = no durability' 'the durability line'
need docs "$r" 'Jepsen' 'cite the Jepsen finding that drives sync_interval: always'
need docs "$r" 'sync_interval: always' 'document sync_interval: always'
need docs "$r" '(operator|JWT).*(production|Production)|(production|Production).*(operator|JWT)' 'document the production JWT mode'
for t in check-fast verify test; do need make "$n/Makefile" "^$t:" "Makefile target $t"; done
need make "$n/Makefile" '^up:' 'Makefile target up (starts only on a fresh auth.conf)'
need make "$n/Makefile" 'nats-gen-conf\.py fresh' 'make up must compare auth.conf with a fresh render'
if [ -n "$manifest" ]; then
  need make "$root/module.json" '"id": "nats"' 'module.json unit id nats'
  need make "$root/module.json" '"kind": "broker"' 'module.json unit kind broker'
fi
if [ -f "$root/repo.yaml" ]; then   # an assembled monorepo: its units list (flow or block entries) must carry this unit
  ru_rc=0; ru_err=$(python3 -I -B "$(dirname "${BASH_SOURCE[0]}")/repo_units.py" "$root/repo.yaml" id=nats kind=broker language=nats path=nats 2>&1) || ru_rc=$?
  case "$ru_rc" in 0) ;; 1) red repo-yaml 'repo.yaml has no unit nats (broker/nats, path nats)' ;; *) red repo-yaml "repo.yaml refused: $ru_err" ;; esac
fi

# --- JSON / alert / metric rules (one python process) -------------------------------------
IFS= read -r -d '' NATS_PY <<'PY'
import sys, json, re, glob, os, datetime
root = sys.argv[1]; n = root + "/nats"
out = []
def red(rule, why): out.append("RED %s: %s" % (rule, why))
def load(p):
    try:
        return json.load(open(p))
    except Exception as e:
        red("json", "%s: %s" % (os.path.relpath(p, root), e)); return None
# queued need/forbid rules (ERE -> python re; POSIX classes translated)
for ln in os.environ.get("NATS_RULES", "").split("\n"):
    if not ln: continue
    kind, rule, f, rx, why = ln.split("\x1f")
    rx = rx.replace("[[:space:]]", r"\s")
    rel = os.path.relpath(f, root)
    if not os.path.isfile(f):
        if kind == "N": red(rule, "missing file " + rel)
        continue
    hit = re.search(rx, open(f).read(), re.M) is not None
    if kind == "N" and not hit: red(rule, "%s (%s)" % (why, rel))
    if kind == "F" and hit: red(rule, "%s (%s)" % (why, rel))
# release age
lock = dict(l.split("=", 1) for l in (x.strip() for x in open(n + "/image.lock")) if "=" in l and not l.startswith("#"))
lock = {k.strip(): v.strip() for k, v in lock.items()}
try:
    d = (datetime.date.fromisoformat(lock["verified_utc"]) - datetime.date.fromisoformat(lock["server.release_utc"])).days
    if d < 7: red("pins", "server release is %d days old at verified_utc (minimum 7)" % d)
except Exception as e:
    red("pins", "dates: %s" % e)
streams = {}; streams_cfg = []
files = sorted(glob.glob(n + "/streams/*.json"))
if not files: red("streams", "no streams/*.json")
for p in files:
    c = load(p)
    if c is None: continue
    nm = os.path.basename(p)
    streams[c.get("name")] = c; streams_cfg.append(c)
    if c.get("name") != nm[:-5]: red("streams", "%s: name must equal the file name" % nm)
    if c.get("storage") != "file": red("streams", "%s: storage must be file" % nm)
    if c.get("retention") not in ("limits", "workqueue", "interest"): red("streams", "%s: retention" % nm)
    if not (c.get("max_age", 0) > 0): red("streams", "%s: max_age must be set (> 0)" % nm)
    if not (c.get("max_bytes", -1) > 0): red("streams", "%s: max_bytes must be set (> 0)" % nm)
    if c.get("discard") not in ("old", "new"): red("streams", "%s: discard must be explicit (old|new)" % nm)
    if not (c.get("duplicate_window", 0) > 0): red("streams", "%s: duplicate_window must be explicit (> 0)" % nm)
    if c.get("num_replicas") not in (1, 3, 5): red("streams", "%s: num_replicas must be 1, 3 or 5 (even counts add no tolerance)" % nm)
    if not c.get("subjects"): red("streams", "%s: subjects" % nm)
dlq = streams.get("DLQ")
if dlq is None: red("dlq", "streams/DLQ.json missing")
elif "$JS.EVENT.ADVISORY.CONSUMER.MAX_DELIVERIES.>" not in dlq.get("subjects", []):
    red("dlq", "DLQ must capture $JS.EVENT.ADVISORY.CONSUMER.MAX_DELIVERIES.>")
cfiles = sorted(glob.glob(n + "/consumers/*.json"))
if not cfiles: red("consumers", "no consumers/*.json")
for p in cfiles:
    c = load(p)
    if c is None: continue
    nm = os.path.basename(p); stream, _, dur = nm[:-5].partition(".")
    if stream not in streams: red("consumers", "%s: stream %s has no streams/ file" % (nm, stream))
    if c.get("durable_name") != dur: red("consumers", "%s: durable_name must equal the file's second part" % nm)
    if c.get("ack_policy") != "explicit": red("consumers", "%s: ack_policy must be explicit" % nm)
    md = c.get("max_deliver", -1)
    if not (isinstance(md, int) and md > 0): red("consumers", "%s: max_deliver must be finite (> 0), -1 is a poison-message loop" % nm)
    if not (c.get("ack_wait", 0) > 0): red("consumers", "%s: ack_wait must be set" % nm)
    if not (c.get("max_ack_pending", -1) > 0): red("consumers", "%s: max_ack_pending must be bounded (> 0)" % nm)
    if c.get("deliver_subject"): red("consumers", "%s: push consumer (deliver_subject); services use pull" % nm)
    bo = c.get("backoff", [])
    if bo and c.get("ack_wait") != bo[0]: red("consumers", "%s: ack_wait must equal backoff[0] (the server forces it and refuses edits otherwise)" % nm)
    if len(c.get("backoff", [])) > (md if isinstance(md, int) else 0): red("consumers", "%s: backoff longer than max_deliver" % nm)
# server.conf: no key may appear twice (a later duplicate silently wins: `http:`, `sync_interval:`)
conf = open(n + "/conf/server.conf").read()
keys = [re.sub(r'["\']', "", k).lower() for k in re.findall(r"(?m)^\s*([A-Za-z_\"']\w*[\"']?)\s*[:=]", re.sub(r"(?m)#.*$", "", conf))]
for k in sorted({k for k in keys if keys.count(k) > 1}): red("conf", "server.conf has key %r %d times (the last one wins)" % (k, keys.count(k)))
if len(re.findall(r"(?m)^\s*jetstream\s*\{", conf)) != 1: red("conf", "server.conf must have exactly one jetstream block")
# include: exactly one, the rendered accounts file (a later include could override anything)
incs = re.findall(r"(?m)^\s*include\s+(\S+)", re.sub(r"(?m)#.*$", "", conf))
if incs != ["./auth.conf"]: red("conf", "server.conf may include only ./auth.conf, once (found %r)" % incs)
if "nats-gen-conf.py" not in open(n + "/bootstrap/gen-auth.sh").read(): red("auth", "gen-auth.sh must render auth.conf with nats-gen-conf.py from auth.json")
# published ports: loopback only
for f in ("compose.yml", "compose.observability.yml"):
    lines = open(n + "/" + f).read().split("\n"); i = 0
    while i < len(lines):
        if re.match(r"^\s+ports:\s*$", lines[i]):
            i += 1
            while i < len(lines) and lines[i].strip().startswith("-"):
                if not re.match(r'^\s*-\s*"127\.0\.0\.1:', lines[i]): red("exposure", "%s publishes a port beyond 127.0.0.1: %s" % (f, lines[i].strip()))
                i += 1
        else: i += 1
# observability
req = [l.strip() for l in open(n + "/observability/required-metrics.txt") if l.strip() and not l.startswith("#")]
if len(req) < 10: red("metrics", "required-metrics.txt has %d names (< 10)" % len(req))
for m in req:
    if not re.fullmatch(r"[a-z][a-z0-9_]*", m): red("metrics", "bad metric name %r" % m)
rules = open(n + "/observability/alerts/nats.rules.yml").read()
used = set(re.findall(r"\b((?:gnatsd|jetstream|nats)_[a-z0-9_]+)", re.sub(r"(?m)^\s*#.*$", "", rules)))
for m in sorted(used - set(req)): red("metrics", "alert rules use %s, which is not in required-metrics.txt" % m)
alerts = re.findall(r"(?m)^\s*-\s*alert:\s*(\S+)", rules)
if len(alerts) < 6: red("alerts", "%d alerts (< 6)" % len(alerts))
tests = open(n + "/observability/alerts/nats.rules.test.yml").read()
rb = open(n + "/observability/RUNBOOK.md").read()
for a in alerts:
    if not re.search(r"alertname:\s*%s\b" % re.escape(a), tests): red("alerts", "%s has no promtool test case" % a)
    if not re.search(r"(?m)^##+\s+%s\s*$" % re.escape(a), rb): red("runbook", "RUNBOOK.md has no section for %s" % a)
    if "runbook_url" not in rules.split("alert: " + a, 1)[-1].split("- alert:", 1)[0]: red("alerts", "%s has no runbook_url annotation" % a)
print("\n".join(out))
PY
py=$(NATS_RULES="$rules" python3 -I -c "$NATS_PY" "$root")
if [ -n "$py" ]; then
  while IFS= read -r l; do echo "$l"; fails=$((fails+1)); done <<< "$py"
fi
ac=$(python3 -I "$root/scripts/nats-gen-conf.py" check "$root" 2>&1)
if [ -n "$ac" ]; then while IFS= read -r l; do echo "$l"; fails=$((fails+1)); done <<< "$ac"; fi
echo "nats-check: FAIL $fails"
[ "$fails" -eq 0 ]
