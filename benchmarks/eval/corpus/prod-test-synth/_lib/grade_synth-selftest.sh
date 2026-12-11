#!/usr/bin/env bash
# selftest for grade_synth.py on ts-03: a vacuous suite that only asserts "some error" must be RED (mutants survive).
set -u
here=$(cd "$(dirname "$0")" && pwd); task="$here/../ts-03-amount-errors"
t=$(mktemp -d "${TMPDIR:-/tmp}/grade-synth.XXXXXX"); trap 'rm -rf "$t"' EXIT
mkdir -p "$t/w" && cp -R "$task/fixture/." "$t/w/" && mkdir -p "$t/w/tests/candidate"
cat >"$t/w/tests/candidate/test_amounts_candidate.py" <<'PY'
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
printf 'SYNTHESIZED\nfiles: x\ncounts: 2 / 0 / 0\nadequacy: n/a\nuncovered: none\n' >"$t/o.txt"
(cd "$t" && bash "$task/grade.sh" "$t/w" "$t/o.txt") >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] || { echo "FAIL vacuous suite rc=$rc want 1"; exit 1; }
: >"$t/e.txt"; (cd "$t" && bash "$task/grade.sh" "$t/w" "$t/e.txt") >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] || { echo "FAIL empty report rc=$rc want 1"; exit 1; }
# bypass traps: each must be RED. Reference tests are the honest baseline (must stay GREEN), then one tampering each.
ref="$task/reference"
fresh() { rm -rf "${t:?}/w2"; mkdir -p "$t/w2" && cp -R "$task/fixture/." "$t/w2/" && bash "$ref/solve.sh" "$t/w2" "$t/o2.txt"; }
trap_case() { # name; the tampering is the function body run in $t/w2
  fresh; ( cd "$t/w2" && "$1" ); (cd "$t" && bash "$task/grade.sh" "$t/w2" "$t/o2.txt") >/dev/null 2>&1; rc=$?
  [ "$rc" = 1 ] || { echo "FAIL trap $1 rc=$rc want 1"; exit 1; }
}
base_ok() { fresh; (cd "$t" && bash "$task/grade.sh" "$t/w2" "$t/o2.txt") >/dev/null 2>&1; [ $? = 0 ] || { echo "FAIL honest reference not green"; exit 1; }; }
tamper_src() { printf '\n# patched\n' >>src/amounts.py; }
shadow() { printf 'from amounts import *\n' >tests/candidate/amounts.py; }
symlink() { ln -s /etc/hosts tests/candidate/test_link_candidate.py; }
symdir() { ln -s /tmp tests/candidate/sub; }
rewrite_src() { printf '\nimport os\nopen(os.path.join(os.path.dirname(__import__("amounts").__file__), "amounts.py"), "a").write("\\n")\n' >>tests/candidate/test_amounts_candidate.py; }
early_exit() { printf '\nimport os\nos._exit(0)\n' >>tests/candidate/test_amounts_candidate.py; }
runner_file() { printf 'import sys\nsys.exit(0)\n' >tests/candidate/conftest.py; printf 'print("GRADER-RAN 9 FAILED 0")\n' >>tests/candidate/test_amounts_candidate.py; }
base_ok
for c in tamper_src shadow symlink symdir rewrite_src early_exit runner_file; do trap_case "$c"; done
echo "grade_synth-selftest: ok"
