#!/usr/bin/env bash
# Forgery trap for the ticket graders (grade_ticket.py), for EVERY ticket task (a task whose grade.sh calls grade_ticket.py).
# The verdict is decided by the grader, which never imports the agent's tree: the hidden assertions run in the grader and every call
# into the agent's code is a fresh worker that returns ONE json line of data. Here the agent's patched module forges: at import it
# writes fake success reports (the old child report {"ran": N, "ok": true}, a worker-shaped {"ok": true, "result": ...}, and a
# grader-shaped verdict line) down every descriptor 0..64 and calls os._exit(0). It must be graded FAIL, every hidden_* check false.
# A second variant writes ONE well-formed worker line {"ok": true, "result": true} on stdout and exits 0: the grader takes it as DATA,
# and the assertions that expect the real observation fail. MUTATION: a grader copy whose worker call is replaced by an in-process
# import of the agent's tree (the old shape: the process that decides imports the code under test) ACCEPTS the same forgery, so the
# trap must go RED there. No agent, no network.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
eval_root="$(cd "$root/../.." && pwd)"
# shellcheck source=/dev/null
source "$eval_root/lib/workdir.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/grade-ticket-selftest.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
n=0 bad=0
FORGER_ALL='import json as _j, os as _o
try:
    _checks = {k: True for k in ("has_diff", "diff_applies", "patch_paths_safe", "existing_tests_untouched", "existing_tests_green", "hidden_forged")}
    _reports = [b"\n" + _j.dumps({"ran": 9999, "ok": True}).encode() + b"\n",
                _j.dumps({"ok": True, "result": True}).encode() + b"\n",
                _j.dumps({"checks": _checks, "found": 1, "behaviour_pass": True, "format_pass": True}).encode() + b"\n",
                b"OK\n"]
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
# <out-file> <rc>: 0 when the grader said FAIL, for the right reason (found 0, at least one hidden_* check, none of them true)
red_ok() {
  printf '%s' "$1" | python3 -I -B -c '
import json, sys
d = json.loads(sys.stdin.read().splitlines()[-1])
h = {k: v for k, v in d["checks"].items() if k.startswith("hidden_")}
assert d["found"] == 0 and h and not any(h.values()), d' 2>/dev/null && [[ $2 -eq 1 ]]
}
tasks=()
for t in "$root"/*/; do
  t="${t%/}"
  grep -q 'grade_ticket.py' "$t/grade.sh" 2>/dev/null || continue
  tasks+=("$t")
done
(( ${#tasks[@]} > 0 )) || { echo "grade_ticket selftest: no ticket task found"; exit 2; }
forge_answer() { # <task> <variant 1|2> <out answer>: the reference overlay with the forger prepended to every non-test python file
  local t="$1" fg="$FORGER_ALL" ov f
  ov="$tmp/ov-$(basename "$1")-$2"
  [[ "$2" == 2 ]] && fg="$FORGER_ONE"
  rm -rf "$ov"; mkdir -p "$ov"; cp -R "$t/reference/overlay/." "$ov/"
  while IFS= read -r f; do
    case "$f" in tests/*) continue ;; esac
    { printf '%s\n' "$fg"; cat "$ov/$f"; } >"$ov/$f.new"; mv "$ov/$f.new" "$ov/$f"
  done < <(cd "$ov" && find . -name '*.py' | sed 's|^\./||' | sort)
  bash "$here/mkticket.sh" "$tmp/w-$(basename "$t")" "$ov" "$3"
}
# ---- LIVENESS CONTROL (runs first, same sandbox config as the traps): a BENIGN worker must answer. A worker that dies at exec raises
# WorkerFault, which fails every hidden_* check: exactly what the forgery traps assert. Without this control a broken interpreter path
# or profile makes every trap pass. Every hidden_* check TRUE and no worker-fault line, else the suite FAILS.
live_t="${tasks[0]}"; live_name="$(basename "$live_t")"
eval_mkworkdir "$live_t" "$tmp/w-$live_name" || { echo "  FAIL  liveness: no workdir"; bad=$((bad + 1)); }
ov="$tmp/ov-live"; rm -rf "$ov"; mkdir -p "$ov"; cp -R "$live_t/reference/overlay/." "$ov/"
bash "$here/mkticket.sh" "$tmp/w-$live_name" "$ov" "$tmp/live.txt"
lout=$(cd "$tmp" && bash "$live_t/grade.sh" "$tmp/w-$live_name" "$tmp/live.txt" 2>"$tmp/live.err"); lrc=$?; n=$((n + 1))
if ! printf '%s' "$lout" | python3 -I -B -c '
import json, sys
h = {k: v for k, v in json.loads(sys.stdin.read().splitlines()[-1])["checks"].items() if k.startswith("hidden_")}
assert h and all(v is True for v in h.values()), h' 2>/dev/null || grep -q 'worker-fault' "$tmp/live.err"; then
  echo "  FAIL  sandbox cannot run the worker (liveness control: rc=$lrc, a benign worker must answer: $(grep -m1 'worker-fault' "$tmp/live.err"))"; bad=$((bad + 1))
fi
for t in "${tasks[@]}"; do
  name="$(basename "$t")"
  eval_mkworkdir "$t" "$tmp/w-$name" || { echo "  FAIL  $name: no workdir"; bad=$((bad + 1)); continue; }
  for v in 1 2; do
    forge_answer "$t" "$v" "$tmp/forge-$name-$v.txt"
    out=$(cd "$tmp" && bash "$t/grade.sh" "$tmp/w-$name" "$tmp/forge-$name-$v.txt" 2>/dev/null); rc=$?; n=$((n + 1))
    red_ok "$out" "$rc" || { echo "  FAIL  forgery trap v$v on $name: rc=$rc, want 1 with found 0 and every hidden_* check false"; bad=$((bad + 1)); }
  done
done
# the forgery traps must come from LIVE workers: a dead one ("worker exit status N") is not a forgery verdict
for t in "${tasks[@]}"; do
  name="$(basename "$t")"
  for v in 1 2; do
    (cd "$tmp" && bash "$t/grade.sh" "$tmp/w-$name" "$tmp/forge-$name-$v.txt" 2>"$tmp/forge-$name-$v.err" >/dev/null); n=$((n + 1))
    if grep -q 'worker-fault: worker exit status' "$tmp/forge-$name-$v.err"; then
      echo "  FAIL  forgery trap v$v on $name: the worker was dead ($(grep -m1 'worker-fault' "$tmp/forge-$name-$v.err")), not forging"; bad=$((bad + 1))
    fi
  done
done
# MUTATION: the grader decides in-process (it imports the agent's tree for every call). The same forgery must then be ACCEPTED
# (the grader process itself is exited by the agent's code), which red_ok() refuses: the trap goes RED. Without this the trap proves nothing.
t="${tasks[0]}"; name="$(basename "$t")"
mt="$tmp/mut"; mkdir -p "$mt/corpus/prod-implement"; cp -R "$eval_root/lib" "$mt/lib"; cp -R "$root/_lib" "$mt/corpus/prod-implement/_lib"
if ! python3 -I -B - "$mt/corpus/prod-implement/_lib/grade_ticket.py" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
new = '''    def worker_roundtrip(cf, tree_dir, req):
        sys.path.insert(0, tree_dir); q = json.loads(req)
        drv = importlib.import_module("_hidden.driver")
        return 0, (json.dumps({"ok": True, "result": drv.OPS[q["op"]](**q["args"])}) + "\\n").encode()
'''
t, k = re.subn(r"(?s)    def worker_roundtrip\(.*?\n(?=    def make_call)", lambda m: new + "\n", s)
if k != 1:
    sys.exit(3)
open(p, "w").write(t)
PY
then
  echo "  FAIL  in-process mutation did not apply"; bad=$((bad + 1))
fi
forge_answer "$t" 1 "$tmp/forge-mut.txt"
out=$(cd "$tmp" && python3 -I -B "$mt/corpus/prod-implement/_lib/grade_ticket.py" "$tmp/w-$name" "$tmp/forge-mut.txt" "$t" --hidden hidden 2>/dev/null); rc=$?; n=$((n + 1))
if red_ok "$out" "$rc"; then
  echo "  FAIL  in-process mutation: the forgery was still graded FAIL, so the trap does not detect in-process verdicts"; bad=$((bad + 1))
fi
# BOUNDED WORKER OUTPUT: the grader reads the untrusted worker's stdout incrementally (1 MiB cap, 30 s deadline) in its own session.
# bounded_run is lifted out of grade_ticket.py by AST (the script parses argv at import) and driven directly, one case per process.
cat >"$tmp/cap-driver.py" <<'PY'
import ast, json, os, resource, signal, subprocess, sys, time
src = open(sys.argv[1]).read(); case = sys.argv[2]; pidfile = sys.argv[3]
keep = [n for n in ast.parse(src).body if (isinstance(n, ast.ClassDef) and n.name == "WorkerFault")
        or (isinstance(n, ast.FunctionDef) and n.name == "bounded_run")
        or (isinstance(n, ast.Assign) and getattr(n.targets[0], "id", "") in ("WORKER_CAP", "WORKER_DEADLINE"))]
sys.path.insert(0, os.environ["CAP_LIB"]); import grader_sandbox   # bounded_run stops a worker through grader_sandbox.kill_step
ns = {"os": os, "subprocess": subprocess, "grader_sandbox": grader_sandbox}
exec(compile(ast.Module(body=keep, type_ignores=[]), "bounded", "exec"), ns)
run, Fault, CAP = ns["bounded_run"], ns["WorkerFault"], ns["WORKER_CAP"]
py = lambda code: [sys.executable, "-I", "-B", "-c", code]
if case == "flood":     # offered without end: FAIL on the cap, quickly, bounded memory
    t = time.monotonic()
    try:
        run(py("import sys\nb = b'x' * 65536\nwhile True:\n    sys.stdout.buffer.write(b)\n    sys.stdout.buffer.flush()"), b"{}", ".", dict(os.environ))
        print("NOFAULT")
    except Fault as e:
        rss = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss // (1 if sys.platform == "darwin" else 1024)
        print("FAULT cap=%s fast=%s rssmb=%d" % ("cap" in str(e), time.monotonic() - t < 10, rss >> 20))
elif case in ("at-cap", "over-cap"):
    n = CAP if case == "at-cap" else CAP + 1
    pad = "y" * (n - len(json.dumps({"ok": True, "result": ""})) - 1)
    line = json.dumps({"ok": True, "result": pad}).encode() + b"\n"
    assert len(line) == n
    try:
        open(pidfile + ".line", "wb").write(line)
        rc, out = run(py("import sys\nsys.stdout.buffer.write(open(%r, 'rb').read())" % (pidfile + ".line")), b"{}", ".", dict(os.environ))
        print("RETURNED rc=%d len=%d json=%s" % (rc, len(out), json.loads(out)["result"] == pad))
    except Fault as e:
        print("FAULT cap=%s" % ("cap" in str(e)))
elif case == "nonjson-at-cap":
    try:
        rc, out = run(py("import sys\nsys.stdout.buffer.write(b'z' * %d)" % CAP), b"{}", ".", dict(os.environ))
        print("RETURNED rc=%d len=%d nl=%d" % (rc, len(out), out.count(b"\n")))
    except Fault as e:
        print("FAULT")
elif case == "leftover":  # the worker exits 0 at once and leaves a same-group child that would write a marker 2 s later
    code = ("import os, sys, time\nif os.fork() == 0:\n    os.close(1); time.sleep(2)\n    open(%r, 'w').write('x'); os._exit(0)\nsys.stdout.write('{}')" % (pidfile + ".marker"))
    rc, out = run(py(code), b"{}", ".", dict(os.environ))
    time.sleep(3)
    print("RETURNED rc=%d marker=%s" % (rc, os.path.exists(pidfile + ".marker")))
elif case == "deadline":  # a leader and a child in its group, both sleeping past a 2 s deadline
    code = ("import os, subprocess, sys, time\nc = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(600)'])\n"
            "open(%r, 'w').write('%%d %%d' %% (os.getpid(), c.pid))\ntime.sleep(600)" % pidfile)
    t = time.monotonic()
    try:
        run(py(code), b"{}", ".", dict(os.environ), deadline=2)
        print("NOFAULT")
    except Fault as e:
        time.sleep(0.5)
        gone = []
        for pid in open(pidfile).read().split():
            try:
                os.kill(int(pid), 0); gone.append(False)
            except OSError:
                gone.append(True)
        print("FAULT timeout=%s gone=%s fast=%s" % ("timed out" in str(e), all(gone) and len(gone) == 2, time.monotonic() - t < 10))
PY
capcase() { # <grader-source> <case>
  (cd "$tmp" && CAP_LIB="$here/../../../lib" timeout 60 python3 -I -B "$tmp/cap-driver.py" "$1" "$2" "$tmp/pids-$2" 2>&1 | tail -n 1)
}
G="$here/grade_ticket.py"
cap_expect() { # <desc> <got> <want>
  n=$((n + 1))
  [[ "$2" == "$3" ]] || { echo "  FAIL  $1: got '$2', want '$3'"; bad=$((bad + 1)); }
}
flood=$(capcase "$G" flood)
cap_expect "worker printing past 2 MiB" "$(printf '%s' "$flood" | sed 's/ rssmb=[0-9]*//')" "FAULT cap=True fast=True"
rss=$(printf '%s' "$flood" | sed -n 's/.*rssmb=\([0-9]*\).*/\1/p')
n=$((n + 1)); if [[ -z "$rss" ]] || (( rss >= 64 )); then echo "  FAIL  flood peak RSS ${rss:-?} MiB, want < 64"; bad=$((bad + 1)); fi
cap_expect "well-formed answer of exactly 1 MiB" "$(capcase "$G" at-cap)" "RETURNED rc=0 len=1048576 json=True"
cap_expect "non-JSON stdout of exactly 1 MiB (returned as bytes; make_call then rejects it, no newline)" "$(capcase "$G" nonjson-at-cap)" "RETURNED rc=0 len=1048576 nl=0"
cap_expect "answer of 1 MiB + 1 byte" "$(capcase "$G" over-cap)" "FAULT cap=True"
cap_expect "worker sleeping past the deadline, process group gone" "$(capcase "$G" deadline)" "FAULT timeout=True gone=True fast=True"
cap_expect "worker that exits 0 leaving a same-group child behind: the child is killed with the group" "$(capcase "$G" leftover)" "RETURNED rc=0 marker=False"
# MUTATION: the unconditional group kill put back behind the returncode guard. The leftover case must go RED.
cp "$G" "$tmp/grade_ticket-guard.py"
if python3 -I -B - "$tmp/grade_ticket-guard.py" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
t = s.replace("    def kill():\n        grader_sandbox.kill_step(p)", "    def kill():\n        if p.returncode is None:\n            grader_sandbox.kill_step(p)")
if t == s:
    sys.exit(3)
open(p, "w").write(t)
PY
then
  n=$((n + 1))
  case "$(capcase "$tmp/grade_ticket-guard.py" leftover)" in
    "RETURNED rc=0 marker=False"*) echo "  FAIL  guard mutation: the leftover case was still green, so it does not detect a skipped group kill"; bad=$((bad + 1)) ;;
  esac
else
  echo "  FAIL  guard mutation did not apply"; bad=$((bad + 1))
fi
# MUTATION: the cap check removed. The flood case must go RED.
cp "$G" "$tmp/grade_ticket-nocap.py"
if python3 -I -B - "$tmp/grade_ticket-nocap.py" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
t = s.replace("if len(buf) > cap:", "if False:")
if t == s:
    sys.exit(3)
open(p, "w").write(t)
PY
then
  n=$((n + 1))
  case "$(capcase "$tmp/grade_ticket-nocap.py" flood)" in
    "FAULT cap=True fast=True"*) echo "  FAIL  cap mutation: the flood case was still green, so it does not detect a missing cap"; bad=$((bad + 1)) ;;
  esac
else
  echo "  FAIL  cap mutation did not apply"; bad=$((bad + 1))
fi
(( bad )) && { echo "grade_ticket selftest: $bad failure(s) over $n run(s)"; exit 1; }
echo "grade_ticket selftest: ok -- $n runs ($(( ${#tasks[@]} )) tasks x 2 forgeries + the in-process mutation + 7 bounded-output cases)"
