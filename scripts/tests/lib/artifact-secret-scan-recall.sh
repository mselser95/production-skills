#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# recall-section helpers (rndset, AK, mut/mrun/err_has, drop_rule); `mut` here replaces section 7's. Sourced (never run) by artifact-secret-scan-selftest.sh and artifact-secret-scan-slow-selftest.sh; the lines are moved unchanged from the single selftest.
# shellcheck disable=SC2034 # the variables here are the sourcing selftests' (and read by them), not this file's
export SECRET_RULES_CONFIG="$ROOT/.gitleaks.toml"
rndset() { LC_ALL=C tr -dc "$1" < /dev/urandom | head -c "$2"; }
AK="AKIA$(rndset 'A-Z2-7' 16)"
mut() { sed -e "$2" "$SCAN" > "$T/mut-$1.sh"; ! cmp -s "$SCAN" "$T/mut-$1.sh"; }   # a mutation that changes nothing is vacuous: it fails here
mrun() { tmo bash "$T/mut-$1.sh" "${@:2}" >"$T/out" 2>"$T/err"; echo $? > "$T/rc"; }
err_has() { grep -q -- "$1" "$T/err"; }
drop_rule() { python3 -I - "$ROOT/.gitleaks.toml" "$1" "$2" <<'PY'
import sys, re
parts = re.split(r'(?m)^(?=\[\[rules\]\])', open(sys.argv[1]).read())
out = [p for p in parts if 'id = "%s"' % sys.argv[2] not in p]
assert len(out) == len(parts) - 1, "rule not found"
open(sys.argv[3], "w").write("".join(out))
PY
}
