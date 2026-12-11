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
(( n > 0 )) || { echo "grade selftest: no task checked"; exit 2; }
(( bad )) && { echo "grade selftest: $bad failure(s) over $n task(s)"; exit 1; }
echo "grade selftest: ok -- $n careless answers all RED"
