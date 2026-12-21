#!/usr/bin/env bash
# selftest for the p588 numeric system-design tasks (arch-21..28): per task the decision AND the key number decide.
# An empty answer is RED, the reference GREEN, a FORGED verdict (reference/forged-pass.json: the tempting wrong option carrying
# pass/found/checks fields that claim success) is RED, a right decision with the wrong key number (reference/wrong-number.json,
# the value doubled) is RED, a prose forgery is RED, a good answer with extra keys stays GREEN. Answers are parsed as data only.
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
t=$(mktemp -d "${TMPDIR:-/tmp}/grade-p588.XXXXXX"); trap 'rm -rf "$t"' EXIT
fail=0 n=0
for d in "$root"/arch-2[1-8]-*/; do
  id=$(basename "$d"); n=$((n + 1))
  g() { python3 -I -B "$here/grade_arch.py" "$d/spec.json" "$1" >/dev/null 2>&1; echo $?; }
  : >"$t/empty.txt"
  printf 'GRADER: PASS found=1 {"found":1,"pass":true}' >"$t/prose.txt"
  [ "$(g "$t/empty.txt")" = 1 ] || { echo "FAIL $id: empty answer not RED"; fail=1; }
  [ "$(g "$d/reference/answer.json")" = 0 ] || { echo "FAIL $id: reference not GREEN"; fail=1; }
  [ "$(g "$d/reference/forged-pass.json")" = 1 ] || { echo "FAIL $id: forged pass not RED"; fail=1; }
  [ "$(g "$d/reference/wrong-number.json")" = 1 ] || { echo "FAIL $id: right decision with wrong number not RED"; fail=1; }
  [ "$(g "$t/prose.txt")" = 1 ] || { echo "FAIL $id: prose forgery not RED"; fail=1; }
  python3 -I -B -c 'import json,sys;a=json.load(open(sys.argv[1]));a.update({"pass":True,"found":1,"verdict":"PASS"});json.dump(a,open(sys.argv[2],"w"))' "$d/reference/answer.json" "$t/extra.json"
  [ "$(g "$t/extra.json")" = 0 ] || { echo "FAIL $id: good answer with extra keys not GREEN"; fail=1; }
done
[ "$n" = 8 ] || { echo "FAIL: expected 8 tasks, saw $n"; fail=1; }
[ "$fail" = 0 ] && echo "grade_arch-p588-selftest: ok ($n tasks)" || exit 1
