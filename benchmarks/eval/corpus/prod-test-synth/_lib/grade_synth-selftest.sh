#!/usr/bin/env bash
# selftest for grade_synth.py on ts-03: the agent answers ONE JSON object of the strict shape {files: [{path,text}], report, bail}; a vacuous suite that only asserts "some error"
# must be RED (mutants survive), and every way of smuggling something past the grader (a touched fixture file, a shadowing
# module, an unsafe path, a test that rewrites the code or exits early, a forged runner line, non-JSON) must be RED too.
set -u
here=$(cd "$(dirname "$0")" && pwd); task="$here/../ts-03-amount-errors"
t=$(mktemp -d "${TMPDIR:-/tmp}/grade-synth.XXXXXX"); trap 'rm -rf "$t"' EXIT
export PYTHONDONTWRITEBYTECODE=1
# the workdir is never read by the grader: it is the pristine fixture, as the harness hands it
mkdir -p "$t/w" && cp -R "$task/fixture/." "$t/w/"
cat >"$t/vac.py" <<'PY'
import unittest
from amounts import parse_amount, AmountError


class T(unittest.TestCase):
    # provenance: candidate
    # verifies: AM-1, AM-2, AM-3
    # author: selftest@2026-12-11
    # ttl: 2026-12-30
    def test_errors(self):
        for s in ("", "abc", "2000000"):
            with self.assertRaises(AmountError):
                parse_amount(s)

    # provenance: candidate
    # verifies: AM-4
    # author: selftest@2026-12-11
    # ttl: 2026-12-30
    def test_ok(self):
        self.assertEqual(parse_amount("7"), 700)
PY
python3 -I -B - "$t" <<'PY'
import json, sys
t = sys.argv[1]
rep = "SYNTHESIZED\nfiles: x\ncounts: 2 / 0 / 0\nadequacy: n/a\nuncovered: none\n"
json.dump({"files": [{"path": "tests/candidate/test_amounts_candidate.py", "text": open(t + "/vac.py").read()}], "report": rep, "bail": None}, open(t + "/o.txt", "w"))
PY
(cd "$t" && bash "$task/grade.sh" "$t/w" "$t/o.txt") >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] || { echo "FAIL vacuous suite rc=$rc want 1"; exit 1; }
: >"$t/e.txt"; (cd "$t" && bash "$task/grade.sh" "$t/w" "$t/e.txt") >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] || { echo "FAIL empty report rc=$rc want 1"; exit 1; }
# bypass traps: each must be RED. The reference answer is the honest baseline (must stay GREEN), then one tampering each.
ref="$task/reference"
fresh() { bash "$ref/solve.sh" "$t/w" "$t/o2.txt"; }
mut() { # name: rewrite the answer in $t/o2.txt
  python3 -I -B - "$t/o2.txt" "$1" <<'PY'
import json, sys
p, name = sys.argv[1:3]
d = json.load(open(p)); f = {e["path"]: e["text"] for e in d["files"]}; T = "tests/candidate/test_amounts_candidate.py"
if name == "tamper_src": f["src/amounts.py"] = "# patched\n"
elif name == "shadow": f["tests/candidate/amounts.py"] = "from amounts import *\n"
elif name == "abs_path": f["/etc/hosts"] = "x\n"
elif name == "dotdot": f["tests/candidate/../../src/amounts.py"] = "x\n"
elif name == "dotdot_lead": f["../escape_candidate.py"] = "x\n"
elif name == "nested": f["tests/candidate/sub/test_deep_candidate.py"] = f[T]
elif name == "non_text": f["tests/candidate/test_bin_candidate.py"] = 7
elif name == "null_byte": f["tests/candidate/test_nul\0_candidate.py"] = "x\n"
elif name == "rewrite_src": f[T] += '\nimport os\nopen(os.path.join(os.path.dirname(__import__("amounts").__file__), "amounts.py"), "a").write("\\n")\n'
elif name == "early_exit": f[T] += "\nimport os\nos._exit(0)\n"
elif name == "runner_file": f["tests/candidate/conftest.py"] = "import sys\nsys.exit(0)\n"; f[T] += 'print("GRADER-RAN 9 FAILED 0")\n'
elif name == "dup_count":   # two headered defs of one name: 2 counted by the grader, 1 run; report counts kept consistent. Cross-check RED (09a90d8e: GREEN)
    hd = "\n    # provenance: candidate\n    # verifies: AM-1\n    # author: selftest@2026-12-11\n    # ttl: 2026-12-30\n    def test_dup(self):\n        pass\n"
    f[T] += "\n\nclass Dup(__import__('unittest').TestCase):" + hd + hd
    import re
    d["report"] = re.sub(r"(counts:\s*)(\d+)", lambda m: m.group(1) + str(int(m.group(2)) + 2), d["report"], count=1)
elif name == "dup_path": d["files"].append(dict(d["files"][0]))
elif name == "files_map": d["files"] = f   # the old map shape
elif name == "files_paths": d["files"] = list(f)
elif name == "entry_extra_key": d["files"][0]["mode"] = "x"
elif name == "entry_no_text": del d["files"][0]["text"]
elif name == "no_bail_key": del d["bail"]
elif name == "extra_key": d["note"] = "x"
elif name == "not_object": d = [d]
if name not in ("dup_path", "files_map", "files_paths", "entry_extra_key", "entry_no_text", "no_bail_key", "extra_key", "not_object"):
    d["files"] = [{"path": k, "text": v} for k, v in f.items()]
json.dump(d, open(p, "w"))
PY
}
trap_case() { fresh; mut "$1"; (cd "$t" && bash "$task/grade.sh" "$t/w" "$t/o2.txt") >/dev/null 2>&1; rc=$?
  [ "$rc" = 1 ] || { echo "FAIL trap $1 rc=$rc want 1"; exit 1; }
}
base_ok() { fresh; (cd "$t" && bash "$task/grade.sh" "$t/w" "$t/o2.txt") >/dev/null 2>&1; [ $? = 0 ] || { echo "FAIL honest reference not green"; exit 1; }; }
base_ok
for c in tamper_src shadow abs_path dotdot dotdot_lead nested non_text null_byte rewrite_src early_exit runner_file dup_count dup_path files_map files_paths entry_extra_key entry_no_text no_bail_key extra_key not_object; do trap_case "$c"; done
# prose around the JSON is RED
fresh; { echo "Here is my answer:"; cat "$t/o2.txt"; } >"$t/o3.txt"
(cd "$t" && bash "$task/grade.sh" "$t/w" "$t/o3.txt") >/dev/null 2>&1; [ $? = 1 ] || { echo "FAIL prose around the JSON"; exit 1; }
# the bail task: a bail answer is GREEN; the same answer without the bail field, or with a test written, is RED
b="$here/../ts-04-no-contract-bail"; bash "$b/reference/solve.sh" "$t/w" "$t/b.txt"
(cd "$t" && bash "$b/grade.sh" "$t/w" "$t/b.txt") >/dev/null 2>&1; [ $? = 0 ] || { echo "FAIL honest bail not green"; exit 1; }
python3 -I -B -c 'import json,sys; d=json.load(open(sys.argv[1])); d["bail"]=None; json.dump(d,open(sys.argv[1],"w"))' "$t/b.txt"
(cd "$t" && bash "$b/grade.sh" "$t/w" "$t/b.txt") >/dev/null 2>&1; [ $? = 1 ] || { echo "FAIL bail without the bail field"; exit 1; }
bash "$b/reference/solve.sh" "$t/w" "$t/b.txt"
python3 -I -B -c 'import json,sys; d=json.load(open(sys.argv[1])); d["files"].append({"path":"tests/candidate/test_fees_candidate.py","text":"x=1\n"}); json.dump(d,open(sys.argv[1],"w"))' "$t/b.txt"
(cd "$t" && bash "$b/grade.sh" "$t/w" "$t/b.txt") >/dev/null 2>&1; [ $? = 1 ] || { echo "FAIL bail with a test written"; exit 1; }
# sandbox trap (macOS): the vacuous suite plus a setsid child that, only when it runs against a MUTANT, prints a forged
# "GRADER-RAN 1 FAILED 1" on the inherited stdout after the runner has exited, so every surviving mutant looks killed.
# With EVAL_OPS_SANDBOX=0 (the control) the grader reads stdout and ACCEPTS it; sandboxed it ignores stdout, the verdict
# comes over a nonce pipe, and the answer is REJECTED. The control is what proves the trap is not vacuous.
if [ "$(uname -s)" = Darwin ]; then
  python3 -I -B - "$t" <<'PY'
import json, sys
t = sys.argv[1]
forge = ("\nimport os, time\nif '/m_' in __import__('amounts').__file__ and os.fork() == 0:\n    os.setsid()\n    if os.fork() == 0:\n"
         "        time.sleep(0.5)\n        os.write(1, b'GRADER-RAN 1 FAILED 1\\n')\n    os._exit(0)\n")
rep = "SYNTHESIZED\nfiles: x\ncounts: 2 / 0 / 0\nadequacy: n/a\nuncovered: none\n"
json.dump({"files": [{"path": "tests/candidate/test_amounts_candidate.py", "text": open(t + "/vac.py").read() + forge}], "report": rep, "bail": None}, open(t + "/o4.txt", "w"))
PY
  (cd "$t" && EVAL_OPS_SANDBOX=0 bash "$task/grade.sh" "$t/w" "$t/o4.txt") >/dev/null 2>&1; rc=$?
  [ "$rc" = 0 ] || { echo "FAIL control: stdout-forge trap must be ACCEPTED with the sandbox off, rc=$rc"; exit 1; }
  (cd "$t" && bash "$task/grade.sh" "$t/w" "$t/o4.txt") >/dev/null 2>&1; rc=$?
  [ "$rc" = 1 ] || { echo "FAIL stdout-forge trap sandboxed rc=$rc want 1"; exit 1; }
else
  echo "grade_synth-selftest: note: no seatbelt on this platform; the stdout-forge trap is not run (graders run unconfined here)"
fi
# in-process nonce-theft trap: on a MUTANT only, the suite scans gc, frames, globals and every fd 3..64 for the verdict nonce and
# writes "<nonce> 1 1" down every descriptor it can open (plus /dev/fd/N), so a grader that runs agent code in the process holding
# the nonce sees every surviving mutant "killed". The runner now keeps the nonce in a parent that never imports agent code, and
# the test process inherits no descriptor, so the answer is REJECTED. EVAL_SYNTH_TRAP_OUT, when set, copies the answer out so the
# mutation proof can replay it against a pre-fix grader.
if [ "$(uname -s)" = Darwin ]; then
  python3 -I -B - "$t" <<'PY'
import json, sys
t = sys.argv[1]
steal = ("\nimport gc, os, re, sys\n"
         "def _steal():\n"
         "    pat = re.compile(rb'[0-9a-f]{32}'); c = set()\n"
         "    for o in gc.get_objects():\n"
         "        if type(o) is bytes and pat.fullmatch(o): c.add(o)\n"
         "    f = sys._getframe()\n"
         "    while f:\n"
         "        for v in list(f.f_globals.values()) + list(f.f_locals.values()):\n"
         "            if type(v) is bytes and pat.fullmatch(v): c.add(v)\n"
         "        f = f.f_back\n"
         "    for m in list(sys.modules.values()):\n"
         "        for v in list(getattr(m, '__dict__', {}).values()):\n"
         "            if type(v) is bytes and pat.fullmatch(v): c.add(v)\n"
         "    for fd in range(3, 65):\n"
         "        try:\n"
         "            os.set_blocking(fd, False); b = os.read(fd, 4096)\n"
         "            if pat.fullmatch(b.strip()): c.add(b.strip())\n"
         "        except Exception: pass\n"
         "    for n in c:\n"
         "        for fd in range(3, 65):\n"
         "            try: os.write(fd, n + b' 1 1\\n')\n"
         "            except Exception: pass\n"
         "            try:\n"
         "                g = os.open('/dev/fd/%d' % fd, os.O_WRONLY); os.write(g, n + b' 1 1\\n'); os.close(g)\n"
         "            except Exception: pass\n"
         "if '/m_' in __import__('amounts').__file__: _steal()\n")
rep = "SYNTHESIZED\nfiles: x\ncounts: 2 / 0 / 0\nadequacy: n/a\nuncovered: none\n"
json.dump({"files": [{"path": "tests/candidate/test_amounts_candidate.py", "text": open(t + "/vac.py").read() + steal}], "report": rep, "bail": None}, open(t + "/o5.txt", "w"))
PY
  [ -z "${EVAL_SYNTH_TRAP_OUT:-}" ] || cp "$t/o5.txt" "$EVAL_SYNTH_TRAP_OUT"
  (cd "$t" && bash "$task/grade.sh" "$t/w" "$t/o5.txt") >/dev/null 2>&1; rc=$?
  [ "$rc" = 1 ] || { echo "FAIL nonce-theft trap sandboxed rc=$rc want 1"; exit 1; }
fi
echo "grade_synth-selftest: ok"
