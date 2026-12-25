#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan-caps-selftest.sh -- the fifth part of artifact-secret-scan-selftest.sh (split so each file stays inside the 60 s budget): the linear-time bounds (equal-width undecodable lines, the continuation join) and the whole-scan wall-time / memory caps (ARTIFACT_SCAN_MAX_SECONDS, ARTIFACT_SCAN_MAX_BYTES). Same helpers (scripts/tests/lib/artifact-secret-scan-*.sh).
# EVERY secret-shaped value is built at run time. gitleaks absent: SKIP locally; REQUIRE_GITLEAKS=1 makes it a FAIL.
# shellcheck source-path=SCRIPTDIR
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$here/../.."
# shellcheck source=lib/artifact-secret-scan-base.sh
. "$here/lib/artifact-secret-scan-base.sh"
# shellcheck source=lib/artifact-secret-scan-recall.sh
. "$here/lib/artifact-secret-scan-recall.sh"
# shellcheck source=lib/artifact-secret-scan-prec.sh
. "$here/lib/artifact-secret-scan-prec.sh"

# a long run of equal-width lines that does not decode as one text is scanned per line ONCE (a retry from the next line is O(n^2): a crafted artifact blows the time budget)
LN="$T/linear"; mkdir -p "$LN"
python3 -I - "$LN" <<'PY'
import sys, os, random
d = sys.argv[1]; r = random.Random(410); al = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
for nm, k in (("l10k.txt", 10000), ("l40k.txt", 40000), ("l50k.txt", 50000)):
    open(os.path.join(d, nm), "w").write("".join("".join(r.choice(al) for _ in range(64)) + "\n" for _ in range(k)))
PY
timed() { python3 -I - "$1" "$2" "${3:-60}" <<'PY'
import sys, os, signal, subprocess
p = subprocess.Popen(["bash", sys.argv[1], sys.argv[2]], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
try:
    rc = p.wait(timeout=float(sys.argv[3]))
except subprocess.TimeoutExpired:
    rc = 124
finally:
    try: os.killpg(p.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError): pass
    p.wait()
print(rc)
PY
}   # prints the exit code only: the argument is a HANG guard (rc 124), never a time bound; stage cost is measured in process CPU time below
# perf: the three scans run concurrently (same bound, same command each)
for _f in l10k l40k l50k; do timed "$SCAN" "$LN/$_f.txt" > "$T/$_f.rc" & done; wait
R10="$(cat "$T/l10k.rc")"; R40="$(cat "$T/l40k.rc")"; R50="$(cat "$T/l50k.rc")"
if [[ "$R10$R40$R50" == "000" ]]; then _r=0; else _r=1; fi; check "50k equal-width undecodable lines scan clean (rc 0)" "$_r"
# the guarded stage is prep.py's b64(): it is run alone, timed in PROCESS CPU time (not wall time: gitleaks is multi-threaded and the host is loaded) and counted in BLINE.match calls
cat > "$T/b64cost.py" <<'PY'
# cost of the prep stage's b64() on equal-width undecodable lines: PROCESS CPU time (time.process_time, load-independent) and the number of BLINE.match / _text calls (~n linear, ~n^2/2 for a retry from the next line)
# usage: python3 -I - SCAN N1 N2 ...   prints "N cpu_s matches texts" per size
import sys, re, random, time
src = open(sys.argv[1]).read()
a = src.index("CONCAT = re.compile("); b = src.index('    return "\\n".join(out)\n', a) + len('    return "\\n".join(out)\n')
g = {"re": re, "sys": sys, "MAXB": 1 << 40}
import base64; g["base64"] = base64
exec(compile(src[a:b], "prep-b64", "exec"), g)
cnt = {"m": 0, "t": 0}
class CB:
    def __init__(s, r): s.r = r
    def match(s, *x): cnt["m"] += 1; return s.r.match(*x)
g["BLINE"] = CB(g["BLINE"]); t0 = g["_text"]
def _t(r): cnt["t"] += 1; return t0(r)
g["_text"] = _t
al = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
for n in map(int, sys.argv[2:]):
    r = random.Random(410); s = "".join("".join(r.choice(al) for _ in range(64)) + "\n" for _ in range(n))
    cnt["m"] = cnt["t"] = 0; c0 = time.process_time(); g["b64"](s); c = time.process_time() - c0
    print(n, "%.3f" % c, cnt["m"], cnt["t"])
PY
b64cost() { python3 -I "$T/b64cost.py" "$@"; }   # SCAN N...: one "N cpu matches texts" line per N
# linear: cpu(2N)/cpu(N) < 3 (N=25k, measured about 2.0-2.4) and the 40k/10k ratio < 6 (4x the lines; quadratic is 16x); the operation count is ~n (a retry from the next line is ~n^2/2)
b64ok() { python3 -I -c '
import sys
c = {int(l.split()[0]): l.split() for l in sys.stdin.read().splitlines()}
n1, n2 = (int(a) for a in sys.argv[1:3]); lim = float(sys.argv[3])
r = float(c[n2][1]) / max(float(c[n1][1]), 0.001)
ops = max(int(c[n][2]) / n for n in c)
sys.exit(0 if r < lim and ops <= 3 else 1)' "$@"; }
mut b64retry 's/^            if j > i + 1:   # the block did not decode.*/            if False:/'; check "mutation b64retry is a real change" $?
b64cost "$T/mut-b64retry.sh" 1000 2000 > "$T/mq.out" & _pmq=$!   # perf: the slow quadratic mutant measures concurrently with the real linear measurements
mut capoff 's/^            if j > i + 1:   # the block did not decode.*/            if False:/;s/^signal.alarm(LEFT)   # mut:cap$/pass/'; check "mutation capoff is a real change" $?
HG="$T/hang-$$-$(rnd 8)"; mkdir -p "$HG"
# perf: the hanging mutant (it runs to its own TMO_S bound, unchanged) runs concurrently with the measurements
( ARTIFACT_SCAN_MAX_SECONDS=1 TMO_S=5 TMPDIR="$HG" tmo bash "$T/mut-capoff.sh" "$LN/l50k.txt" >/dev/null 2>&1; echo $? > "$T/hg.rc" ) & _phg=$!
B64L="$(b64cost "$SCAN" 25000 50000 10000 40000)"
echo "artifact-secret-scan-selftest: b64 stage cpu s / BLINE.match calls: $(echo "$B64L" | tr '\n' ' ')" >&2
b64ok 25000 50000 3 <<< "$B64L"; check "the b64 stage is linear: cpu(50k lines)/cpu(25k lines) < 3 and <= 3 BLINE.match calls per line (process CPU time, not wall time)" $?
b64ok 10000 40000 6 <<< "$B64L"; check "the b64 stage is not super-linear: cpu(40k lines) < 6x cpu(10k lines) (process CPU time)" $?
wait "$_pmq"; MQ="$(cat "$T/mq.out")"
! b64ok 1000 2000 3 <<< "$MQ"; check "MUTATION the failed block retried from the next line: the b64 stage goes quadratic (op count ~n/2 per line, cpu ratio ~4)" $?
# the continuation-join regex (norm's CONCAT) is linear: a quote followed by a long run of blanks used to backtrack O(n^2) (two adjacent optional blank runs)
python3 -I -c 'import sys; open(sys.argv[1], "w").write("\"" + " " * 40000 + "x\n")' "$LN/blanks40k.txt"
CR="$(timed "$SCAN" "$LN/blanks40k.txt" 120)"
if [[ "$CR" == 0 ]]; then _r=0; else _r=1; fi; check "a quote and 40k blanks scan clean (rc 0; 120 s is a hang guard, not a bound)" "$_r"
# the guarded stage is CONCAT.sub alone, read out of the scan file under test and timed in PROCESS CPU time on a quote and N blanks: cpu(4N)/cpu(N) with N=5k (linear ~4, the old two-optional-runs regex ~16). Each timed run is repeated until it is >= 50 ms of CPU (a call is ~0.1 ms linear), the per-call cost is the median of 3
cat > "$T/concatcost.py" <<'PY'
# usage: python3 -I concatcost.py SCAN N1 N2  prints "cpu(N2)/cpu(N1) cpu(N1) cpu(N2)" (seconds per call)
import sys, re, time, math
src = open(sys.argv[1]).read()
line = [l for l in src.splitlines() if l.startswith("CONCAT = re.compile(")][0]
g = {"re": re}; exec(line, g)
def cpu(n):
    s = '"' + " " * n + "x"; sub = g["CONCAT"].sub
    c0 = time.process_time(); sub("", s); one = max(time.process_time() - c0, 1e-5)
    reps = max(1, math.ceil(0.05 / one)); v = []
    for _ in range(3):
        c0 = time.process_time()
        for _ in range(reps): sub("", s)
        v.append((time.process_time() - c0) / reps)
    return sorted(v)[1]
n1, n2 = int(sys.argv[2]), int(sys.argv[3])
c1 = cpu(n1); c2 = cpu(n2)
print("%.2f %.6f %.6f" % (c2 / c1, c1, c2))
PY
concat_ratio() { python3 -I "$T/concatcost.py" "$@"; }
concat_lin() { python3 -I -c 'import sys; sys.exit(0 if 2.5 < float(sys.argv[1].split()[0]) < 8 else 1)' "$1"; }
python3 -I - "$SCAN" "$T/mut-concat.sh" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = '(?:(?:\\+|\\.\\.|\\.|&|\\|\\|)[ \\t\\r\\n]*)?'
b = '(?:\\+|\\.\\.|\\.|&|\\|\\|)?[ \\t\\r\\n]*'
assert s.count(a) == 1
open(sys.argv[2], "w").write(s.replace(a, b))
PY
check "mutation concat (the old two-optional-runs regex) is a real change" $?
concat_ratio "$T/mut-concat.sh" 5000 20000 > "$T/mcl.out" & _pmc=$!   # perf: the quadratic mutant measures concurrently with the real measurement
CL="$(concat_ratio "$SCAN" 5000 20000)"
echo "artifact-secret-scan-caps-selftest: CONCAT.sub cpu(20k blanks)/cpu(5k blanks), cpu(5k), cpu(20k): $CL" >&2
concat_lin "$CL"; check "the continuation join is linear: 2.5 < cpu(20k blanks)/cpu(5k blanks) < 8 (process CPU time of CONCAT.sub alone, each run >= 50 ms)" $?
wait "$_pmc"; MCL="$(cat "$T/mcl.out")"
echo "artifact-secret-scan-caps-selftest: MUTATION CONCAT cpu ratio, cpu(5k), cpu(20k): $MCL" >&2
! concat_lin "$MCL"; check "MUTATION old quadratic continuation join: cpu(20k blanks)/cpu(5k blanks) is outside the linear window (RED)" $?
cmp -s "$ROOT/.gitleaks.toml" "$ROOT/prod-new/template/.gitleaks.toml"; check "the root and template .gitleaks.toml are byte-identical" $?
# prep-stage wall-time cap (ARTIFACT_SCAN_MAX_SECONDS): over it is exit 2 with the message, never a partial pass; a bad value is exit 2
printf 'ok\n' > "$T/cap-ok.txt"
for v in 0 abc -1 86401 1.5 '' ' 5' 99999999; do
  ARTIFACT_SCAN_MAX_SECONDS="$v" run "$T/cap-ok.txt"; rc_is 2 && err_has 'ARTIFACT_SCAN_MAX_SECONDS'; check "an invalid ARTIFACT_SCAN_MAX_SECONDS ('$v') is exit 2, never ignored" $?
done
for v in 30 300 86400 007; do ARTIFACT_SCAN_MAX_SECONDS="$v" run "$T/cap-ok.txt"; rc_is 0; check "a valid ARTIFACT_SCAN_MAX_SECONDS ($v) scans normally (rc 0)" $?; done
mut capslow 's/^            if j > i + 1:   # the block did not decode.*/            if False:/'; check "mutation capslow (the b64retry runaway, used to make the prep stage slow) is a real change" $?
mut b64mem 's/^    if 65 \* (s.count.*/    if False:/'; check "mutation b64mem is a real change" $?
ARTIFACT_SCAN_MAX_SECONDS=1 TMO_S=60 mrun capslow "$LN/l50k.txt"; rc_is 2 && err_has 'scan exceeded 1 s; result incomplete'; check "a prep stage over ARTIFACT_SCAN_MAX_SECONDS is exit 2 with 'scan exceeded 1 s; result incomplete' (fail closed, no partial pass)" $?
wait "$_phg"; HRC="$(cat "$T/hg.rc")"; if [[ "$HRC" != 2 ]]; then _r=0; else _r=1; fi; check "MUTATION cap check removed: the runaway prep stage is no longer stopped by the cap (not exit 2, here the hard timeout: RED)" "$_r"
if [[ "$HRC" == 124 ]]; then _r=0; else _r=1; fi; check "the hung mutant is killed by the per-run timeout (rc 124 = RED, the mutant was caught)" "$_r"
# p695: "no process found" proves nothing unless the process lister can SEE one (a sandbox denial or a minimal container finds nothing and every absence check passes vacuously): start a sentinel child and require pgrep to list it.
pl_usable() { local p out me n=1; me="${BASHPID:-$$}"; sleep 300 & p=$!; out="$(pgrep -P "$me" 2>/dev/null)"; case $'\n'"$out"$'\n' in *$'\n'"$p"$'\n'*) n=0 ;; esac; kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; return $n; }
if pl_usable; then
if [[ -z "$(pgrep -f "$HG" || true)" ]]; then _r=0; else _r=1; fi; check "a timed-out mutant leaves no process behind (pgrep on its unique temp path is empty)" "$_r"
elif [[ ${CI:-} == true ]]; then check "a timed-out mutant leaves no process behind (pgrep on its unique temp path is empty) (pgrep cannot list a sentinel child on a CI host)" 1; else echo "SKIP (host): a timed-out mutant leaves no process behind (pgrep on its unique temp path is empty) (pgrep cannot list processes here)" >&2; fi
# the cap covers the whole scan: a gitleaks stage (here a stub that outlives the cap) over it is exit 2, not a hang and not a pass
SG="$T/stub-gl-$$-$(rnd 8)"; mkdir -p "$SG"; PINV="$(awk -F'\t' '$0 !~ /^#/ && $1 == "gitleaks" { print $2; exit }' "$ROOT/benchmarks/tool-pins.tsv")"   # the stub reports the pinned version (a scanner that resolves gitleaks through pinned-tool.sh refuses an override at any other version)
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" = version ] && { echo %s; exit 0; }\nsleep 40\n' "$PINV" > "$SG/gitleaks"; chmod +x "$SG/gitleaks"
ST0=$SECONDS; GITLEAKS="$SG/gitleaks" ARTIFACT_SCAN_MAX_SECONDS=2 TMO_S=30 run "$T/cap-ok.txt"; STD=$((SECONDS-ST0))
echo "artifact-secret-scan-caps-selftest: the capped gitleaks stub stage took ${STD}s" >&2
rc_is 2 && err_has 'scan exceeded 2 s; result incomplete'; check "a gitleaks stage over ARTIFACT_SCAN_MAX_SECONDS is exit 2 with 'scan exceeded 2 s; result incomplete'" $?
if pl_usable; then
if [[ -z "$(pgrep -f "$SG" || true)" ]]; then _r=0; else _r=1; fi; check "the capped gitleaks stub leaves no process behind" "$_r"
elif [[ ${CI:-} == true ]]; then check "the capped gitleaks stub leaves no process behind (pgrep cannot list a sentinel child on a CI host)" 1; else echo "SKIP (host): the capped gitleaks stub leaves no process behind (pgrep cannot list processes here)" >&2; fi
mut capd 's/^capd() .*# mut:capd$/capd() { "$@"; }/'; check "mutation capd (no timeout on the later stages) is a real change" $?
GITLEAKS="$SG/gitleaks" ARTIFACT_SCAN_MAX_SECONDS=1 TMO_S=4 mrun capd "$T/cap-ok.txt"; rc_is 124; check "MUTATION no whole-scan cap after prep: the stub gitleaks runs past the cap (hard timeout rc 124: RED)" $?
if pl_usable; then
if [[ -z "$(pgrep -f "$SG" || true)" ]]; then _r=0; else _r=1; fi; check "the timed-out capd mutant leaves no process behind" "$_r"
elif [[ ${CI:-} == true ]]; then check "the timed-out capd mutant leaves no process behind (pgrep cannot list a sentinel child on a CI host)" 1; else echo "SKIP (host): the timed-out capd mutant leaves no process behind (pgrep cannot list processes here)" >&2; fi
for _ in $(seq 1 40); do rnd 16; echo; done > "$T/mem.txt"   # 680 bytes (under the cap) but 40 lines: the lines list is the cost
ARTIFACT_SCAN_MAX_BYTES=1000 run "$T/mem.txt"; rc_is 2 && err_has 'b64 working set over the cap'; check "the b64 stage's lines list is charged against ARTIFACT_SCAN_MAX_BYTES: over it is exit 2" $?
ARTIFACT_SCAN_MAX_BYTES=1000 mrun b64mem "$T/mem.txt"; ! err_has 'b64 working set'; check "MUTATION b64 working-set charge removed: the b64 stage no longer refuses over the cap" $?
echo "artifact-secret-scan-caps-selftest: $n ok, $fail failed"
[[ $fail == 0 ]]
