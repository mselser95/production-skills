#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan-selftest.sh -- scripts/artifact-secret-scan.sh must FAIL on a secret planted in a file that an upload
# step publishes, pass on a clean one, ignore a file the upload does not list, and fail closed without gitleaks; and every
# actions/upload-artifact step of .github/workflows/pr.yaml must be preceded by a scan step over the SAME paths and be gated
# on that step's success. EVERY secret-shaped value is built here at run time from /dev/urandom or split string pieces: no
# secret-shaped literal is committed. gitleaks absent: SKIP locally; REQUIRE_GITLEAKS=1 makes it a FAIL (CI shards install it).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$here/../.."
SCAN="${ARTIFACT_SCAN:-$ROOT/scripts/artifact-secret-scan.sh}"
WF="${PR_WORKFLOW:-$ROOT/.github/workflows/pr.yaml}"
GL="${GITLEAKS:-$(command -v gitleaks || true)}"
[[ -z "$GL" && -x "$(go env GOPATH 2>/dev/null)/bin/gitleaks" ]] && GL="$(go env GOPATH)/bin/gitleaks"
if [[ -z "$GL" ]]; then
  if [[ "${REQUIRE_GITLEAKS:-}" == 1 ]]; then echo "FAIL: gitleaks not found and REQUIRE_GITLEAKS=1" >&2; exit 1; fi
  echo "SKIP: gitleaks not installed (REQUIRE_GITLEAKS=1 makes this a failure)"; exit 0
fi
export GITLEAKS="$GL"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
n=0; fail=0
check() { n=$((n+1)); if [[ "$2" != 0 ]]; then echo "FAIL: $1" >&2; fail=$((fail+1)); fi; }
rnd() { LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$1"; }
run() { bash "$SCAN" "$@" >"$T/out" 2>"$T/err"; echo $? > "$T/rc"; }
rc_is() { [[ "$(cat "$T/rc")" == "$1" ]]; }

# fixture upload dir: what a shard would publish
U="$T/up"; mkdir -p "$U/.evidence"
printf 'suite\tstatus\nfoo-selftest.sh\tok\n' > "$U/.evidence/results.tsv"
run "$U/.evidence/results.tsv"; rc_is 0; check "clean evidence file passes (rc 0)" $?

# 1. a runtime-built GitHub token value in a listed file -> RED, value never printed
tok="gh""p_$(rnd 36)"
printf 'suite\tstatus\nleak\tTOKEN=%s\n' "$tok" > "$U/.evidence/results.tsv"
run "$U/.evidence/results.tsv"; rc_is 1; check "planted token value in an uploaded file fails the scan (rc 1)" $?
! grep -qF "$tok" "$T/out" "$T/err"; check "the scan never prints the planted value" $?
grep -q 'results.tsv:2 rule=' "$T/err"; check "the finding names file, line and rule" $?

# 2. an env dump (name only, no value shape) -> RED
printf 'GITHUB_%s=x\n' "TOKEN" > "$U/.evidence/results.tsv"
run "$U/.evidence/results.tsv"; rc_is 1; check "env-dump token name fails the scan" $?
printf 'ACTIONS_RUNTIME_%s=x\n' "TOKEN" > "$U/.evidence/results.tsv"
run "$U/.evidence/results.tsv"; rc_is 1; check "ACTIONS_RUNTIME token name fails the scan" $?

# 3. a PEM block header -> RED
printf -- '-----%s RSA PRIVATE KEY-----\n' "BEGIN" > "$U/.evidence/results.tsv"
run "$U/.evidence/results.tsv"; rc_is 1; check "PEM header fails the scan" $?

# 4. exactness: a secret in a file the upload does NOT list is not this step's business; a glob lists it when it matches
printf 'ok\n' > "$U/.evidence/results.tsv"; printf 'T=%s\n' "$tok" > "$U/.evidence/other.log"
run "$U/.evidence/results.tsv"; rc_is 0; check "an unlisted file is not scanned (the scan covers exactly the upload paths)" $?
run "$U/.evidence/*.log"; rc_is 1; check "a glob that lists the file scans it" $?
run "$U/.evidence/*.nothing"; rc_is 0; check "a glob matching nothing scans nothing (the upload's if-no-files-found owns that)" $?

# 5. fail closed without gitleaks
GITLEAKS=/nonexistent PATH=/usr/bin:/bin bash "$SCAN" "$U/.evidence/results.tsv" >"$T/out" 2>"$T/err"; echo $? > "$T/rc"
rc_is 2; check "no gitleaks: exit 2, never a silent pass" $?

# 6. workflow wiring: each upload-artifact step has a scan step right before it over the same paths, gated on its success
cat > "$T/wire.py" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
bad = 0; ups = 0
for jn, job in wf["jobs"].items():
    steps = job.get("steps", [])
    for i, s in enumerate(steps):
        if not str(s.get("uses", "")).startswith("actions/upload-artifact@"):
            continue
        ups += 1
        paths = [p.strip() for p in str(s["with"]["path"]).splitlines() if p.strip()]
        prev = steps[i-1] if i else {}
        sid = prev.get("id")
        run = str(prev.get("run", ""))
        if "scripts/artifact-secret-scan.sh" not in run or not sid:
            print("%s step %d: no scan step with an id right before the upload" % (jn, i)); bad += 1; continue
        if prev.get("if") != "always()":
            print("%s step %d: the scan step must run under always()" % (jn, i)); bad += 1
        miss = [p for p in paths if p not in run]
        if miss:
            print("%s step %d: scan does not list upload path(s) %s" % (jn, i, miss)); bad += 1
        if "steps.%s.outcome == 'success'" % sid not in str(s.get("if", "")):
            print("%s step %d: upload not gated on the scan's success" % (jn, i)); bad += 1
print("uploads=%d bad=%d" % (ups, bad))
sys.exit(1 if bad or ups < 3 else 0)
PY
python3 -I "$T/wire.py" "$WF" > "$T/wire" 2>&1
check "every upload-artifact step is preceded by a scan of its exact paths and gated on it ($(tail -1 "$T/wire"))" $?
# mutations of the workflow copy: the wiring check must go RED on each
sed "s/steps\.[a-z-]*\.outcome == 'success'/true/" "$WF" > "$T/m1.yaml"
python3 -I "$T/wire.py" "$T/m1.yaml" >/dev/null 2>&1; [[ $? == 1 ]]; check "MUTATION upload no longer gated on the scan: wiring check RED" $?
python3 -I "$T/wire.py" "$T/m1.yaml" >/dev/null 2>&1; [[ $? == 1 ]] && echo "MUTATION-RED: upload-ungated"
sed 's#scripts/artifact-secret-scan.sh#scripts/true.sh#' "$WF" > "$T/m2.yaml"
python3 -I "$T/wire.py" "$T/m2.yaml" >/dev/null 2>&1; [[ $? == 1 ]]; check "MUTATION scan step removed from before the uploads: wiring check RED" $?
python3 -I "$T/wire.py" "$T/m2.yaml" >/dev/null 2>&1; [[ $? == 1 ]] && echo "MUTATION-RED: scan-step-removed"

echo "artifact-secret-scan-selftest: $n ok, $fail failed"
[[ $fail == 0 ]]
