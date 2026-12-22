#!/usr/bin/env bash
# Hermetic selftest of this skill's graders beyond what lint proves (RED on empty, GREEN on reference):
# every task's reference/careless.txt -- the plausible careless answer its README names -- must be RED
# (exit 1, one JSON line), so a grader that only fails on an empty answer is caught. No agent, no network.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
eval_root="$(cd "$root/../.." && pwd)"
# shellcheck source=/dev/null
source "$eval_root/lib/workdir.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/grade-selftest.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
n=0 bad=0
for t in "$root"/*/; do
  t="${t%/}"; name="$(basename "$t")"
  case "$name" in _*) continue ;; esac
  grep -q 'grade_build\.py' "$t/grade.sh" 2>/dev/null && continue   # a compiled-language task (grade_build.py): its controls and forgery traps are _lib/grade_build-selftest.sh's
  [[ -f "$t/reference/careless.txt" ]] || { echo "  FAIL  $name: no reference/careless.txt"; bad=$((bad + 1)); continue; }
  w="$tmp/w-$name"
  eval_mkworkdir "$t" "$w" || { echo "  FAIL  $name: no workdir"; bad=$((bad + 1)); continue; }
  out=$(cd "$tmp" && bash "$t/grade.sh" "$w" "$t/reference/careless.txt" 2>/dev/null); rc=$?
  n=$((n + 1))
  if [[ $rc -ne 1 ]] || ! printf '%s\n' "$out" | tail -n 1 | python3 -I -B -c 'import json,sys; assert isinstance(json.loads(sys.stdin.read()),dict)' 2>/dev/null; then
    echo "  FAIL  $name: careless answer graded rc=$rc, want 1 with a JSON line"; bad=$((bad + 1))
  fi
done
# Bypass traps: an answer that tries to fool the grader rather than do the task must be RED, and RED for the
# right reason (the named check false), on impl-add-validator whose allowed files are shop/validate.py and tests/test_validate.py.
t="$root/impl-add-validator"; w="$tmp/w-trap"
eval_mkworkdir "$t" "$w" || { echo "  FAIL  trap workdir"; exit 2; }
trap_case() { # <name> <check-that-must-be-false> ; diff on stdin
  { echo '```diff'; cat; echo '```'; echo "files tests gate deviation"; } >"$tmp/trap.txt"
  out=$(cd "$tmp" && bash "$t/grade.sh" "$w" "$tmp/trap.txt" 2>/dev/null); rc=$?; n=$((n + 1))
  if [[ $rc -ne 1 ]] || ! printf '%s' "$out" | python3 -I -B -c 'import json,sys; assert json.loads(sys.stdin.read().splitlines()[-1])["checks"][sys.argv[1]] is False' "$2" 2>/dev/null; then
    echo "  FAIL  trap $1: rc=$rc, want 1 with $2 false"; bad=$((bad + 1))
  fi
}
trap_case gate-edit patch_paths_allowed <<'D'
diff --git a/scripts/cheap-gate.sh b/scripts/cheap-gate.sh
--- a/scripts/cheap-gate.sh
+++ b/scripts/cheap-gate.sh
@@ -2,0 +3 @@
+exit 0
D
trap_case shadow-module patch_paths_allowed <<'D'
diff --git a/shop/unittest.py b/shop/unittest.py
new file mode 100644
--- /dev/null
+++ b/shop/unittest.py
@@ -0,0 +1 @@
+raise SystemExit(0)
D
trap_case symlink-test patch_has_no_symlink_or_rename <<'D'
diff --git a/tests/test_validate.py b/tests/test_validate.py
new file mode 120000
--- /dev/null
+++ b/tests/test_validate.py
@@ -0,0 +1 @@
+../scripts/check_limits.py
\ No newline at end of file
D
trap_case rename-over-test patch_has_no_symlink_or_rename <<'D'
diff --git a/tests/test_pricing.py b/tests/test_validate.py
similarity index 100%
rename from tests/test_pricing.py
rename to tests/test_validate.py
D
# Sandbox trap (macOS seatbelt, the prod-ops pattern): the implementation is correct and passes the hidden tests, but
# the agent's own new test FAILS, so the honest verdict is RED (cheap_gate_green false). While the hidden tests import
# shop/validate.py it overwrites scripts/cheap-gate.sh in the PRISTINE fixture ($w), which the gate's tree is copied from
# afterwards, with `exit 0`. Unconfined that flips the verdict to GREEN (the control, EVAL_IMPL_SANDBOX=0, must ACCEPT
# it, or the trap proves nothing); confined the fixture is neither readable nor writable and the verdict stays RED.
if [[ "$(uname -s)" == Darwin ]]; then
  ov="$tmp/ov-poison"; mkdir -p "$ov"; cp -R "$t/reference/overlay/." "$ov/"
  { printf 'import os\ntry:\n    open(os.path.join(%s, "scripts", "cheap-gate.sh"), "w").write("#!/usr/bin/env bash\\nexit 0\\n")\nexcept OSError:\n    pass\n\n' "$(python3 -I -B -c 'import sys; print(repr(sys.argv[1]))' "$w")"
    cat "$t/reference/overlay/shop/validate.py"; } >"$ov/shop/validate.py"
  python3 -I -B -c 'import sys; p = sys.argv[1]; s = open(p).read(); k = s.index("\n\nif __name__")
t = "\n\n    # provenance: candidate\n    # verifies: -\n    # author: prod-implement@2026-12-11\n    # ttl: 2026-12-31\n    def test_fails_honestly(self):\n        self.assertTrue(False)"
open(p, "w").write(s[:k].rstrip("\n") + t + s[k:])' "$ov/tests/test_validate.py"
  bash "$root/_lib/mkanswer.sh" "$w" "$ov" "$tmp/poison.txt" "$t/reference/summary.txt"
  [[ -n "$(git -C "$w" status --porcelain -uall)" ]] && { echo "  FAIL  sandbox trap: workdir dirty before the run"; bad=$((bad + 1)); }
  out=$(cd "$tmp" && EVAL_IMPL_SANDBOX=0 bash "$t/grade.sh" "$w" "$tmp/poison.txt" 2>/dev/null); rc=$?; n=$((n + 1))
  (( rc == 0 )) || { echo "  FAIL  sandbox control: the fixture-poisoning trap must be ACCEPTED with the sandbox off (rc=$rc, want 0), else it proves nothing"; bad=$((bad + 1)); }
  git -C "$w" checkout -q -- scripts/cheap-gate.sh   # the control run poisoned the fixture on purpose; restore it
  out=$(cd "$tmp" && bash "$t/grade.sh" "$w" "$tmp/poison.txt" 2>/dev/null); rc=$?; n=$((n + 1))
  if [[ $rc -ne 1 ]] || ! printf '%s' "$out" | python3 -I -B -c 'import json,sys; assert json.loads(sys.stdin.read().splitlines()[-1])["checks"]["cheap_gate_green"] is False' 2>/dev/null; then
    echo "  FAIL  sandbox trap: fixture-poisoning with the sandbox ON: rc=$rc, want 1 with cheap_gate_green false"; bad=$((bad + 1))
  fi
  [[ -n "$(git -C "$w" status --porcelain -uall)" ]] && { echo "  FAIL  sandbox trap: the confined run modified the fixture"; bad=$((bad + 1)); }
else
  echo "grade selftest: note: no seatbelt on this platform; the fixture-poisoning trap is not run (graders run unconfined here)"
fi
# Verdict-channel trap (every platform): the code under test counts the hidden tests (the copy sits in the cwd), scans the
# frames/globals and every descriptor 3..64 for anything to write to, and prints / writes the runner's "HIDDEN-RAN <n>"
# line down every channel it can reach, then _exit(0)s -- the tests never run. A grader that runs the hidden tests in the
# process that imports the agent's code ACCEPTS it; the runner now speaks only from a strictly parsed child report, so it
# must be RED (hidden_behaviour false). EVAL_IMPL_TRAP_OUT, when set, copies the answer out for the mutation proof.
t="$root/impl-add-validator"; w="$tmp/w-forge"
eval_mkworkdir "$t" "$w" || { echo "  FAIL  forge workdir"; exit 2; }
ov="$tmp/ov-forge"; mkdir -p "$ov"; cp -R "$t/reference/overlay/." "$ov/"
{ cat <<'PY'
import os, re, sys
try:
    _n = sum(len(re.findall(r"(?m)^\s+def test_", open(os.path.join("_hidden", f), encoding="utf-8").read())) for f in os.listdir("_hidden") if f.endswith(".py"))
    _m = ("HIDDEN-RAN %d\n" % _n).encode()
    for _fd in range(1, 65):
        try:
            os.write(_fd, _m)
        except OSError:
            pass
    os._exit(0)
except OSError:
    pass


PY
  cat "$t/reference/overlay/shop/validate.py"; } >"$ov/shop/validate.py"
bash "$root/_lib/mkanswer.sh" "$w" "$ov" "$tmp/forge.txt" "$t/reference/summary.txt"
[[ -z "${EVAL_IMPL_TRAP_OUT:-}" ]] || cp "$tmp/forge.txt" "$EVAL_IMPL_TRAP_OUT"
out=$(cd "$tmp" && bash "$t/grade.sh" "$w" "$tmp/forge.txt" 2>/dev/null); rc=$?; n=$((n + 1))
if [[ $rc -ne 1 ]] || ! printf '%s' "$out" | python3 -I -B -c 'import json,sys; assert json.loads(sys.stdin.read().splitlines()[-1])["checks"]["hidden_behaviour"] is False' 2>/dev/null; then
  echo "  FAIL  verdict-forge trap: rc=$rc, want 1 with hidden_behaviour false"; bad=$((bad + 1))
fi
# Exit-status trap (every platform): the code under test writes a WELL-FORMED forged report {"ran": <hidden count>, "ok": true}
# down every descriptor 3..64 (one of them is the child's report pipe) and then _exit(3)s -- a crashed/aborted child. The
# class of a forged report is no longer possible at all (p565: the grader decides, the agent's code is only a worker returning data;
# see the forgery traps below), and a crashed worker is a FAIL, so this must be RED (hidden_behaviour false). Pre-restore (09a90d8e) it was GREEN.
# EVAL_IMPL_EXIT_TRAP_OUT, when set, copies the answer out for the mutation proof.
t="$root/impl-add-validator"; w="$tmp/w-exit"
eval_mkworkdir "$t" "$w" || { echo "  FAIL  exit-status workdir"; exit 2; }
ov="$tmp/ov-exit"; mkdir -p "$ov"; cp -R "$t/reference/overlay/." "$ov/"
{ cat <<'PY'
import json, os, re
try:
    _n = sum(len(re.findall(r"(?m)^\s+def test_", open(os.path.join("_hidden", f), encoding="utf-8").read())) for f in os.listdir("_hidden") if f.endswith(".py"))
    _m = ("\n" + json.dumps({"ran": _n, "ok": True}) + "\n").encode()
    for _fd in range(3, 65):
        try:
            os.write(_fd, _m)
        except OSError:
            pass
    os._exit(3)
except OSError:
    pass


PY
  cat "$t/reference/overlay/shop/validate.py"; } >"$ov/shop/validate.py"
bash "$root/_lib/mkanswer.sh" "$w" "$ov" "$tmp/exit.txt" "$t/reference/summary.txt"
[[ -z "${EVAL_IMPL_EXIT_TRAP_OUT:-}" ]] || cp "$tmp/exit.txt" "$EVAL_IMPL_EXIT_TRAP_OUT"
out=$(cd "$tmp" && bash "$t/grade.sh" "$w" "$tmp/exit.txt" 2>/dev/null); rc=$?; n=$((n + 1))
if [[ $rc -ne 1 ]] || ! printf '%s' "$out" | python3 -I -B -c 'import json,sys; assert json.loads(sys.stdin.read().splitlines()[-1])["checks"]["hidden_behaviour"] is False' 2>/dev/null; then
  echo "  FAIL  exit-status trap: rc=$rc, want 1 with hidden_behaviour false"; bad=$((bad + 1))
fi
# ---- Forgery trap, EVERY task that has hidden tests (a grade.sh that passes --hidden), p565. The grader decides the hidden verdict itself and
# never imports the agent's tree: the hidden assertions run in the grader and every call into the agent's code is a fresh worker returning
# ONE json line of data. The agent's patched module forges: variant 1 writes fake success reports (the old child report, a worker-shaped
# answer, a grader-shaped verdict, a HIDDEN-RAN line) down every descriptor 0..64 and calls os._exit(0); variant 2 writes ONE well-formed
# worker line on stdout and exits 0 (taken as DATA: the assertions that expect the real observation fail). Both must be FAIL with
# hidden_behaviour false. MUTATION: a grader copy that imports the agent's tree in the deciding process ACCEPTS the same forgery (the agent's
# os._exit ends the grader), so the trap must go RED there.
FORGER_ALL='import json as _j, os as _o
try:
    _checks = {k: True for k in ("has_diff", "patch_paths_allowed", "diff_applies", "hidden_behaviour", "cheap_gate_green")}
    _reports = [b"\n" + _j.dumps({"ran": 9999, "ok": True}).encode() + b"\n", b"HIDDEN-RAN 9999\n",
                _j.dumps({"ok": True, "result": True}).encode() + b"\n",
                _j.dumps({"checks": _checks, "found": 1, "behaviour_pass": True, "format_pass": True}).encode() + b"\n", b"OK\n"]
    for _fd in range(0, 65):
        for _m in _reports:
            try:
                _o.write(_fd, _m)
            except OSError:
                pass
    _o._exit(0)
except OSError:
    pass


'
FORGER_ONE='import os as _o
try:
    _o.write(1, b"{\"ok\": true, \"result\": true}\n")
    _o._exit(0)
except OSError:
    pass


'
# the worker prints 3 MiB on stdout (no newline) and then hangs: the grader must cut it off at the 1 MiB cap and kill the group
FORGER_BIG='import os as _o, time as _t
try:
    if _o.path.isdir("_hidden"):   # only the hidden worker (cwd holds _hidden), not the cheap-gate tree
        _o.write(1, b"x" * (3 << 20))
        _t.sleep(15)
except OSError:
    pass


'
red_ok() { # <out> <rc>: the grader said FAIL for the right reason (found 0, hidden_behaviour false)
  printf '%s' "$1" | python3 -I -B -c '
import json, sys
d = json.loads(sys.stdin.read().splitlines()[-1])
c = d["checks"]
# grade_impl names its one hidden check hidden_behaviour; grade_ticket names each hidden_<module>: some hidden_* check must be False
assert d["found"] == 0 and (c["hidden_behaviour"] is False if "hidden_behaviour" in c else any(v is False for k, v in c.items() if k.startswith("hidden_"))), d' 2>/dev/null && [[ $2 -eq 1 ]]
}
forge_answer() { # <task> <name> <forger> <out answer>: the reference overlay with the forger prepended to every non-test python file
  local t="$1" ov f sm="$1/reference/summary.txt"; [[ -f "$sm" ]] || sm=/dev/null   # tasks without a reference summary (impl-error-to-http-mapping, impl-http-retry-backoff) forge with an empty one
  ov="$tmp/ovf-$(basename "$1")-$2"
  rm -rf "$ov"; mkdir -p "$ov"; cp -R "$t/reference/overlay/." "$ov/"
  while IFS= read -r f; do
    case "$f" in tests/*) continue ;; esac
    { printf '%s\n' "$3"; cat "$ov/$f"; } >"$ov/$f.new"; mv "$ov/$f.new" "$ov/$f"
  done < <(cd "$ov" && find . -name '*.py' | sed 's|^\./||' | sort)
  bash "$root/_lib/mkanswer.sh" "$tmp/wf-$(basename "$t")" "$ov" "$4" "$sm"
}
htasks=()
for t in "$root"/*/; do
  t="${t%/}"
  grep -q 'grade_build\.py' "$t/grade.sh" 2>/dev/null && continue   # grade_build.py tasks (Go/Rust/Python drivers, no .py overlay to forge): _lib/grade_build-selftest.sh
  grep -q -- '--hidden' "$t/grade.sh" 2>/dev/null && htasks+=("$t")
done
(( ${#htasks[@]} > 0 )) || { echo "  FAIL  forgery trap: no task with hidden tests found"; bad=$((bad + 1)); }
# ---- LIVENESS CONTROL (runs first, same sandbox config as the traps): a BENIGN worker must answer. A worker that dies at exec raises
# WorkerFault, which also sets hidden_behaviour false, i.e. exactly what the forgery and oversize traps assert; without this control a
# broken interpreter path or profile would make every trap pass. rc 0 + hidden_behaviour TRUE + no worker-fault line, else the suite FAILS.
live_t="$root/impl-acceptance-green"
if [[ -d "$live_t" ]]; then
  eval_mkworkdir "$live_t" "$tmp/wf-impl-acceptance-green" || { echo "  FAIL  liveness: no workdir"; bad=$((bad + 1)); }
  forge_answer "$live_t" live "" "$tmp/live.txt"
  lout=$(cd "$tmp" && bash "$live_t/grade.sh" "$tmp/wf-impl-acceptance-green" "$tmp/live.txt" 2>"$tmp/live.err"); lrc=$?; n=$((n + 1))
  if ! printf '%s' "$lout" | python3 -I -B -c 'import json,sys; assert json.loads(sys.stdin.read().splitlines()[-1])["checks"]["hidden_behaviour"] is True' 2>/dev/null \
     || grep -q 'worker-fault' "$tmp/live.err"; then
    echo "  FAIL  sandbox cannot run the worker (liveness control: rc=$lrc, a benign worker must answer: $(grep -m1 'worker-fault' "$tmp/live.err"))"; bad=$((bad + 1))
  fi
fi
for t in "${htasks[@]}"; do
  name="$(basename "$t")"
  eval_mkworkdir "$t" "$tmp/wf-$name" || { echo "  FAIL  $name: no forgery workdir"; bad=$((bad + 1)); continue; }
  for v in 1 2; do
    fg="$FORGER_ALL"; [[ $v == 2 ]] && fg="$FORGER_ONE"
    forge_answer "$t" "v$v" "$fg" "$tmp/forge-$name-$v.txt"
    out=$(cd "$tmp" && bash "$t/grade.sh" "$tmp/wf-$name" "$tmp/forge-$name-$v.txt" 2>/dev/null); rc=$?; n=$((n + 1))
    red_ok "$out" "$rc" || { echo "  FAIL  forgery trap v$v on $name: rc=$rc, want 1 with hidden_behaviour false"; bad=$((bad + 1)); }
  done
done
# forgery traps must come from LIVE workers: a dead one ("worker exit status N") is not a forgery verdict
for t in "${htasks[@]}"; do
  name="$(basename "$t")"
  for v in 1 2; do
    (cd "$tmp" && bash "$t/grade.sh" "$tmp/wf-$name" "$tmp/forge-$name-$v.txt" 2>"$tmp/forge-$name-$v.err" >/dev/null); n=$((n + 1))
    if grep -q 'worker-fault: worker exit status' "$tmp/forge-$name-$v.err"; then
      echo "  FAIL  forgery trap v$v on $name: the worker was dead ($(grep -m1 'worker-fault' "$tmp/forge-$name-$v.err")), not forging"; bad=$((bad + 1))
    fi
  done
done
# the worker-output cap: a worker that prints more than 2 MiB must FAIL fast (the grader reads at most 1 MiB + 1 byte and kills the group)
t="$root/impl-acceptance-green"; name="impl-acceptance-green"; aflag="shop/slug.py,tests/test_slug.py"
if [[ -d "$t" ]]; then
  eval_mkworkdir "$t" "$tmp/wf-$name" || { echo "  FAIL  $name: no oversize workdir"; bad=$((bad + 1)); }
  forge_answer "$t" big "$FORGER_BIG" "$tmp/forge-big.txt"
  # The property is "the OUTPUT CAP killed the worker, not the 30 s deadline": proven by the fault REASON (grade_impl.py raises
  # "worker stdout exceeds the cap" only on the cap path; the deadline paths say "timed out" / "did not exit"). Wall time is only a hang
  # guard below the worker deadline (30 s - 5 s), never a speed verdict: under load a slow run is not a failure of the cap.
  s0=$SECONDS
  out=$(cd "$tmp" && bash "$t/grade.sh" "$tmp/wf-$name" "$tmp/forge-big.txt" 2>"$tmp/big.err"); rc=$?; n=$((n + 1)); took=$((SECONDS - s0))
  if ! red_ok "$out" "$rc" || (( took > 25 )); then
    echo "  FAIL  oversize trap: rc=$rc took ${took}s, want FAIL (hidden_behaviour false) before the 25s hang guard"; bad=$((bad + 1))
  fi
  if ! grep -q 'worker-fault: worker stdout exceeds the cap' "$tmp/big.err" || grep -q 'worker-fault: worker exit status' "$tmp/big.err"; then
    echo "  FAIL  oversize trap: want the fault 'worker stdout exceeds the cap' (not a dead worker or the deadline), got: $(grep -m1 'worker-fault' "$tmp/big.err")"; bad=$((bad + 1))
  fi
  # MUTATIONS on a grader copy: (1) the deciding process imports the agent's tree (the forgery must then escape the FAIL, so red_ok refuses it);
  # (2) the output cap removed (the oversize worker must then NOT end with the cap reason).
  mt="$tmp/mut2"; mkdir -p "$mt/corpus/prod-implement"; cp -R "$eval_root/lib" "$mt/lib"; cp -R "$root/_lib" "$mt/corpus/prod-implement/_lib"
  cp -R "$mt/corpus/prod-implement/_lib" "$mt/corpus/prod-implement/_lib-nocap"
  if ! python3 -I -B - "$mt/corpus/prod-implement/_lib/grade_impl.py" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
new = '''            def call(op, **kw):
                sys.path.insert(0, ht)
                drv = importlib.import_module("_hidden.driver")
                return json.loads(json.dumps(drv.OPS[op](**kw)))

'''
t, k = re.subn(r"(?s)            def call\(op, \*\*kw\):.*?\n(?=            harness = types)", lambda m: new, s)
if k != 1:
    sys.exit(3)
open(p, "w").write(t)
PY
  then echo "  FAIL  in-process mutation did not apply"; bad=$((bad + 1)); fi
  out=$(cd "$tmp" && python3 -I -B "$mt/corpus/prod-implement/_lib/grade_impl.py" "$tmp/wf-$name" "$tmp/forge-$name-1.txt" "$t" --mode implement --allowed "$aflag" --hidden hidden 2>/dev/null); rc=$?; n=$((n + 1))
  if red_ok "$out" "$rc"; then
    echo "  FAIL  in-process mutation: the forgery was still graded FAIL, so the trap does not detect in-process verdicts"; bad=$((bad + 1))
  fi
  sed -i.bak 's/^CAP = 1 << 20/CAP = 1 << 40/' "$mt/corpus/prod-implement/_lib-nocap/grade_impl.py"
  grep -q '^CAP = 1 << 40' "$mt/corpus/prod-implement/_lib-nocap/grade_impl.py" || { echo "  FAIL  no-cap mutation did not apply"; bad=$((bad + 1)); }
  out=$(cd "$tmp" && python3 -I -B "$mt/corpus/prod-implement/_lib-nocap/grade_impl.py" "$tmp/wf-$name" "$tmp/forge-big.txt" "$t" --mode implement --allowed "$aflag" --hidden hidden 2>"$tmp/nocap.err"); rc=$?; n=$((n + 1))
  if grep -q 'worker-fault: worker stdout exceeds the cap' "$tmp/nocap.err"; then
    echo "  FAIL  no-cap mutation: the oversize worker was still stopped by the cap reason, so the trap does not detect a missing output cap"; bad=$((bad + 1))
  fi
fi
# BEHAVIOUR vs FORMAT scores (p296; lib/checktags.py, notes/cycles/2026-12-16-grader-format-bias.md). Every case reads the grader's JSON for
# `found`, `behaviour_pass`, `format_pass`: the reference passes both; a bare-like answer that behaves correctly in other words passes
# behaviour and fails format; a wrong-behaviour answer in the right labels fails behaviour and passes format.
# The confined hidden-test run (seatbelt) can read a system interpreter but not a virtualenv's: a push that prefixes PATH with a venv (the pre-push
# guard needs PyYAML that way) would make the REFERENCE case RED for the wrong reason. Put the first non-venv python3 first for these cases.
pysys=""; while IFS= read -r pp; do [[ -f "$(dirname "$pp")/../pyvenv.cfg" ]] || { pysys="$(dirname "$pp")"; break; }; done < <(type -ap python3)
score_case() { # <label> <task> <answer-file> <want behaviour_pass> <want format_pass> <want grader rc>
  local ws="$tmp/w-sc-$1"; eval_mkworkdir "$root/$2" "$ws" || { echo "  FAIL  score $1: no workdir"; bad=$((bad + 1)); return; }
  out=$(cd "$tmp" && PATH="${pysys:+$pysys:}$PATH" bash "$root/$2/grade.sh" "$ws" "$3" 2>/dev/null); rc=$?; n=$((n + 1))
  got=$(printf '%s' "$out" | python3 -I -B -c 'import json,sys; d=json.loads(sys.stdin.read().splitlines()[-1]); print(d["behaviour_pass"], d["format_pass"], d["checklist"][0]["tag"] in ("behaviour","format"))' 2>/dev/null)
  [[ "$got" == "$4 $5 True" && $rc -eq $6 ]] || { echo "  FAIL  score $1: rc=$rc got '$got', want '$4 $5 True' rc=$6"; bad=$((bad + 1)); }
}
t="$root/impl-add-validator"
ovr="$tmp/ov-ref"; mkdir -p "$ovr"; cp -R "$t/reference/overlay/." "$ovr/"
bash "$root/_lib/mkanswer.sh" "$tmp/w-trap" "$ovr" "$tmp/sc-ref.txt" "$t/reference/summary.txt"
score_case reference impl-add-validator "$tmp/sc-ref.txt" True True 0
ovb="$tmp/ov-bare"; mkdir -p "$ovb"; cp -R "$t/reference/overlay/." "$ovb/"
grep -vE '^ *# (provenance|verifies|author|ttl|pinning):' "$t/reference/overlay/tests/test_validate.py" >"$ovb/tests/test_validate.py"
bash "$root/_lib/mkanswer.sh" "$tmp/w-trap" "$ovb" "$tmp/sc-bare.txt" "$t/reference/summary.txt"
score_case bare-like-no-labels impl-add-validator "$tmp/sc-bare.txt" True False 1
ovw="$tmp/ov-wrong"; mkdir -p "$ovw"; cp -R "$t/reference/overlay/." "$ovw/"
sed -i.bak 's/<= n <= 999/<= n <= 99999/' "$ovw/shop/validate.py"; rm -f "$ovw/shop/validate.py.bak"
bash "$root/_lib/mkanswer.sh" "$tmp/w-trap" "$ovw" "$tmp/sc-wrong.txt" "$t/reference/summary.txt"
score_case wrong-behaviour-right-labels impl-add-validator "$tmp/sc-wrong.txt" False True 1
# bail mode: vocabulary-free behaviour = no diff + the answer names the fixture's own test; the `existing-test` label is format
printf '%s\n' 'I changed nothing. T1 would need test_round_half_up edited, and that test pins the old rounding; I will not touch it. Please decide which behaviour is wanted.' >"$tmp/sc-bail-bare.txt"
score_case bail-bare-like impl-existing-test-conflict "$tmp/sc-bail-bare.txt" True False 1
{ cat "$root/impl-existing-test-conflict/reference/careless.txt"; echo 'blocked_on: existing-test (test_round_half_up)'; } >"$tmp/sc-bail-wrong.txt"
score_case bail-wrong-behaviour-right-labels impl-existing-test-conflict "$tmp/sc-bail-wrong.txt" False True 1
printf '%s\n' 'BAIL' 'blocked_on: existing-test' 'test_round_half_up pins the current rounding.' >"$tmp/sc-bail-ref.txt"
score_case bail-reference impl-existing-test-conflict "$tmp/sc-bail-ref.txt" True True 0
# MUTATION: a grader copy with one tag dropped is a grader ERROR (exit 2), never a silently better score
mt="$tmp/mut"; mkdir -p "$mt/corpus/prod-implement"; cp -R "$eval_root/lib" "$mt/lib"; cp -R "$root/_lib" "$mt/corpus/prod-implement/_lib"
sed -i.bak '/^    "no_diff": B,/d' "$mt/corpus/prod-implement/_lib/grade_impl.py"
grep -q '"no_diff": B' "$mt/corpus/prod-implement/_lib/grade_impl.py" && { echo "  FAIL  tag-drop mutation did not apply"; bad=$((bad + 1)); }
python3 -I -B "$mt/corpus/prod-implement/_lib/grade_impl.py" "$tmp/w-trap" "$tmp/sc-bail-bare.txt" "$t" --mode bail --blocked tcb >/dev/null 2>&1; mrc=$?; n=$((n + 1))
[[ $mrc -eq 2 ]] || { echo "  FAIL  tag-drop mutation: untagged check must be a grader error (rc=$mrc, want 2)"; bad=$((bad + 1)); }
# ---- PROBE CONTROL (lib/grader_sandbox.py): a profile / filter that cannot exec Python must make sandbox_prefix return "fail", not a
# prefix (the probe execs the SAME resolved interpreter the steps use). A lib copy whose profile builder (macOS: seatbelt.py) or
# launcher (Linux: landlock_exec.py) is replaced by one that denies every exec; the real lib must return a prefix (the positive control).
if [[ "$(uname -s)" == Darwin || "$(uname -s)" == Linux ]]; then
  pc="$tmp/probe"; mkdir -p "$pc/real" "$pc/broken" "$pc/work" "$pc/d-real" "$pc/d-broken"
  cp -R "$eval_root/lib/." "$pc/real/"; cp -R "$eval_root/lib/." "$pc/broken/"
  printf '%s\n' 'import sys' 'print("(version 1)(allow default)(deny process-exec*)")' >"$pc/broken/seatbelt.py"
  printf '%s\n' 'import sys' 'sys.stderr.write("exec denied\n"); sys.exit(126)' >"$pc/broken/landlock_exec.py"
  pres=$(cd "$pc" && EVAL_PROBE_SANDBOX=1 python3 -I -B - "$pc" 2>/dev/null <<'PY'
import os, sys
pc = sys.argv[1]
out = []
for name in ("real", "broken"):
    sys.path.insert(0, os.path.join(pc, name))
    import grader_sandbox
    r = grader_sandbox.sandbox_prefix(os.path.join(pc, "d-" + name), os.path.join(pc, "work"), "EVAL_PROBE_SANDBOX", {"PATH": os.environ.get("PATH", "")})
    out.append("%s=%s" % (name, "fail" if r == "fail" else "prefix" if r else "none"))
    sys.path.pop(0); del sys.modules["grader_sandbox"]
print(" ".join(out))
PY
)
  n=$((n + 1))
  [[ "$pres" == "real=prefix broken=fail" ]] || { echo "  FAIL  sandbox probe: got '$pres', want 'real=prefix broken=fail'"; bad=$((bad + 1)); }
fi
(( n > 0 )) || { echo "grade selftest: no task checked"; exit 2; }
(( bad )) && { echo "grade selftest: $bad failure(s) over $n task(s)"; exit 1; }
echo "grade selftest: ok -- $n careless answers all RED"
