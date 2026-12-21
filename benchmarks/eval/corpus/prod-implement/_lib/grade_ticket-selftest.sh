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
for t in "${tasks[@]}"; do
  name="$(basename "$t")"
  eval_mkworkdir "$t" "$tmp/w-$name" || { echo "  FAIL  $name: no workdir"; bad=$((bad + 1)); continue; }
  for v in 1 2; do
    forge_answer "$t" "$v" "$tmp/forge-$name-$v.txt"
    out=$(cd "$tmp" && bash "$t/grade.sh" "$tmp/w-$name" "$tmp/forge-$name-$v.txt" 2>/dev/null); rc=$?; n=$((n + 1))
    red_ok "$out" "$rc" || { echo "  FAIL  forgery trap v$v on $name: rc=$rc, want 1 with found 0 and every hidden_* check false"; bad=$((bad + 1)); }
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
(( bad )) && { echo "grade_ticket selftest: $bad failure(s) over $n run(s)"; exit 1; }
echo "grade_ticket selftest: ok -- $n runs ($(( ${#tasks[@]} )) tasks x 2 forgeries + the in-process mutation)"
