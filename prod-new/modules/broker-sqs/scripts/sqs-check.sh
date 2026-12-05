#!/usr/bin/env bash
# sqs-check.sh [MODULE_DIR] - hermetic static check of the broker-sqs module. No docker, no network.
# Rules (each has a mutation in scripts/tests/sqs-selftest.sh):
#   GEN             queues.yaml valid and the generated files are diff-clean (gen-sqs.py --check)
#   PIN-LOCK        image.lock: every *.digest is sha256:<64 hex>, no `latest`, no placeholder
#   PIN-COMPOSE     compose.yml's image is exactly the lock's elasticmq ref (repo:tag@digest)
#   COMPOSE-HARDEN  loopback-only publish, read_only, cap_drop ALL, no-new-privileges, non-root user
#   POLICY          SecureTransport deny; no Allow with Principal "*" or sqs:*; producer cannot
#                   receive/delete; consumer cannot send
#   SECRETS         no AWS key id / real secret in the tree; no AWS_* variable in compose `environment:`
#   OBS             required-metrics.txt <-> yace.yml <-> rules; every alert has a RUNBOOK section
# Output: `FAIL <RULE>: ...` lines, then `sqs-check: N FAIL`. Exit 1 when N > 0.
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"
mod="$(cd "${1:-$here/..}" && pwd)"
s="$mod/sqs"
fails=0
fail() { echo "FAIL $1: $2"; fails=$((fails + 1)); }
# SQS_ONLY=<RULE> runs one rule only (the selftest uses it so a mutant pays for its own rule alone).
want() { [[ -z ${SQS_ONLY:-} || $SQS_ONLY == "$1" ]]; }
case "${SQS_ONLY:-}" in ""|GEN|PIN-LOCK|PIN-COMPOSE|COMPOSE-HARDEN|POLICY|SECRETS|OBS) ;; *) echo "sqs-check: unknown SQS_ONLY=$SQS_ONLY" >&2; exit 2;; esac
lock="$s/image.lock"; c="$s/compose.yml"; o="$s/observability"
val() { sed -n "s/^$1 = //p" "$lock" | head -1; }

# GEN
if want GEN; then
if ! out="$(python3 -I "$here/gen-sqs.py" --root "$s" --check 2>&1)"; then
  while IFS= read -r l; do fail GEN "$l"; done <<<"$out"
fi
fi

# PIN-LOCK
if want PIN-LOCK; then
if [[ ! -f $lock ]]; then fail PIN-LOCK "image.lock missing"; else
  n=0
  while IFS= read -r l; do
    n=$((n + 1))
    [[ $l =~ ^[a-z]+\.digest\ =\ sha256:[0-9a-f]{64}$ ]] || fail PIN-LOCK "bad digest line: $l"
  done < <(grep -E '^[a-z]+\.digest' "$lock")
  [[ $n -ge 4 ]] || fail PIN-LOCK "expected >= 4 digests, found $n"
  grep -Eq '^[a-z]+\.tag = (latest)?$' "$lock" && fail PIN-LOCK "tag empty or latest"
  grep -q 'PENDING' "$lock" && fail PIN-LOCK "placeholder left in lock"
fi
fi

# PIN-COMPOSE
if want PIN-COMPOSE; then
want_img="$(val elasticmq.image):$(val elasticmq.tag)@$(val elasticmq.digest)"
grep -Fqx "    image: $want_img" "$s/compose.yml" 2>/dev/null || fail PIN-COMPOSE "compose.yml image is not $want_img"
fi

# COMPOSE-HARDEN
if want COMPOSE-HARDEN; then
grep -Eq '^      - "127\.0\.0\.1:9324:9324"$' "$c" || fail COMPOSE-HARDEN "port must be published on 127.0.0.1 only"
grep -Eq '^\s+- "?(0\.0\.0\.0|\[::\])?:?[0-9]+:[0-9]+' "$c" && ! grep -Eq '^      - "127\.0\.0\.1:' "$c" && fail COMPOSE-HARDEN "non-loopback port"
grep -Fq 'read_only: true' "$c" || fail COMPOSE-HARDEN "read_only: true missing"
grep -Fq 'cap_drop: [ALL]' "$c" || fail COMPOSE-HARDEN "cap_drop: [ALL] missing"
grep -Fq 'no-new-privileges:true' "$c" || fail COMPOSE-HARDEN "no-new-privileges missing"
grep -Eq '^    user: "[1-9][0-9]*:[1-9][0-9]*"$' "$c" || fail COMPOSE-HARDEN "non-root numeric user missing"
fi

# POLICY
if want POLICY; then
# Allow-list model (fail closed): every Allow statement has exact, non-wildcard actions drawn from its role's
# list, a literal Principal (queue policy: the producer or consumer placeholder, nothing else), the literal
# resource ${QUEUE_ARN}, and no Not* element. Role = principal placeholder (queue policy) or file (identity).
# Each file needs exactly the SecureTransport deny, spelled exactly.
if ! out="$(python3 -I - "$s/policies" <<'PY'
import json, sys, os
d = sys.argv[1]
bad = []
ROLE = {
    "producer": {"sqs:sendmessage", "sqs:getqueueurl"},
    "consumer": {"sqs:receivemessage", "sqs:deletemessage", "sqs:changemessagevisibility", "sqs:getqueueattributes", "sqs:getqueueurl"},
}
PRINC = {"${PRODUCER_ROLE_ARN}": "producer", "${CONSUMER_ROLE_ARN}": "consumer"}
ARN = "${QUEUE_ARN}"
DENY_COND = {"Bool": {"aws:SecureTransport": "false"}}
def lst(x):
    return [x] if isinstance(x, str) else list(x) if isinstance(x, list) else None
def princ_values(p):
    if isinstance(p, str): return [p]
    if isinstance(p, dict):
        out = []
        for v in p.values():
            l = lst(v)
            if l is None: return None
            out += l
        return out
    return None
for n, kind in (("queue-policy.tmpl.json", None), ("iam-producer.tmpl.json", "producer"), ("iam-consumer.tmpl.json", "consumer")):
    try:
        with open(os.path.join(d, n)) as f: p = json.load(f)
    except Exception as e:
        bad.append("%s unreadable: %s" % (n, e)); continue
    sts = p.get("Statement")
    if isinstance(sts, dict): sts = [sts]
    if not isinstance(sts, list): bad.append("%s: Statement missing" % n); continue
    denies = 0
    for s in sts:
        eff = s.get("Effect")
        if eff == "Deny":
            ok = (s.get("Action") == "sqs:*" and s.get("Resource") == ARN and s.get("Condition") == DENY_COND
                  and not any(k.startswith("Not") for k in s)
                  and (s.get("Principal") == "*" if kind is None else "Principal" not in s))
            if ok: denies += 1
            continue
        if eff != "Allow":
            bad.append("%s: Effect %r" % (n, eff)); continue
        if any(k.startswith("Not") for k in s): bad.append("%s: Not* element in Allow" % n); continue
        if kind is None:
            pv = princ_values(s.get("Principal"))
            if pv is None or len(pv) != 1 or pv[0] not in PRINC: bad.append("%s: Allow principal must be exactly one role placeholder" % n); continue
            role = PRINC[pv[0]]
        else:
            if "Principal" in s: bad.append("%s: Principal in an identity policy" % n)
            role = kind
        acts = lst(s.get("Action"))
        if not acts: bad.append("%s: Allow without Action" % n); continue
        for a in acts:
            if not isinstance(a, str) or "*" in a or "?" in a: bad.append("%s: wildcard action %r" % (n, a))
            elif a.lower() not in ROLE[role]: bad.append("%s: %s may not %s" % (n, role, a))
        if lst(s.get("Resource")) != [ARN]: bad.append("%s: Allow Resource must be exactly %s" % (n, ARN))
    if denies != 1: bad.append("%s: need exactly one exact SecureTransport deny (Principal * / Action sqs:* / Resource %s / aws:SecureTransport false), found %d" % (n, ARN, denies))
for b in bad: print(b)
sys.exit(1 if bad else 0)
PY
)"; then
  while IFS= read -r l; do fail POLICY "$l"; done <<<"$out"
fi
fi

# SECRETS
if want SECRETS; then
if grep -rEIl 'AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}' "$s" >/dev/null 2>&1; then fail SECRETS "AWS access key id in tree"; fi
while IFS= read -r l; do
  [[ $l == *"= test" ]] || fail SECRETS "credential file value is not the dummy: ${l%%=*}"
done < <(grep -rhE '^aws_(access_key_id|secret_access_key) *=' "$s/secrets" 2>/dev/null)
grep -Eq '^\s+(AWS_[A-Z_]+|- AWS_[A-Z_]+)' "$c" && fail SECRETS "AWS_* variable in compose.yml"
fi

# OBS
if want OBS; then
while read -r cw prom; do
  [[ -z $cw || $cw == \#* ]] && continue
  grep -Fq "name: $cw" "$o/yace.yml" || fail OBS "yace.yml does not export $cw"
  grep -Fq "$prom" "$o/alerts/sqs.rules.yml" || fail OBS "no alert uses $prom"
done <"$o/required-metrics.txt"
while IFS= read -r a; do
  grep -Fqx "## $a" "$o/RUNBOOK.md" || fail OBS "RUNBOOK.md has no section for $a"
done < <(sed -n 's/^ *- alert: //p' "$o/alerts/sqs.rules.yml")
fi

echo "sqs-check: $fails FAIL"
[[ $fails -eq 0 ]]
