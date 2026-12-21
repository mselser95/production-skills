#!/usr/bin/env bash
# probe-excludes-selftest.sh -- verifier of the shared PROBE_GREP_EXCLUDES list in
# verify-standard.sh: a recursive grep that walks the repo tree must not count a
# file living in a nested checkout (.claude/worktrees/*), vendor/ or node_modules/.
# provenance: derived -- guards "a row passes or fails only on THIS tree's files".
#
# For three families (property tests, benchmarks, golden/compat files) the
# converted line is extracted from the probe by its assignment, run in a fixture
# where the ONLY qualifying file is under .claude/worktrees/x (must count 0),
# and again with the same file in the real tree (must count 1).
# PROBE_SRC=<file> points it at another verify-standard.sh (RED on 983e1ba).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
probe="${PROBE_SRC:-}"
if [[ -z "$probe" ]]; then
  for c in "${here}/verify-standard.sh" "${here}/../verify-standard.sh"; do [[ -f "$c" ]] && { probe="$c"; break; }; done
fi
[[ -f "$probe" ]] || { echo "probe-excludes-selftest: FAIL -- cannot locate verify-standard.sh" >&2; exit 1; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fails=0; n=0   # n = checks actually executed
bad() { echo "probe-excludes-selftest: FAIL -- $*" >&2; fails=$((fails+1)); }

# count <line-prefix> <var> <fixture> -> value of <var> after running that line
count() {
  local line
  line=$(grep -m1 -F "$1" "$probe") || { bad "line '$1' not found in $probe"; echo x; return; }
  { grep -E '^PROBE_GREP_EXCLUDES=' "$probe"; echo "$line"; echo "echo \"\$$2\""; } >"$tmp/s.sh"
  (cd "$3" && bash "$tmp/s.sh" 2>/dev/null)
}
fx() { rm -rf "$tmp/fx"; mkdir -p "$tmp/fx/pkg" "$tmp/fx/.claude/worktrees/x/pkg" "$tmp/fx/vendor/v"; echo "$tmp/fx"; }

check() { # check <name> <line-prefix> <var> <content-line> <filename> <countkind>
  local d o
  d=$(fx); printf '%s\n%s\n' 'package pkg' "$4" >"$d/.claude/worktrees/x/pkg/$5"
  cp "$d/.claude/worktrees/x/pkg/$5" "$d/vendor/v/$5"
  o=$(count "$2" "$3" "$d")
  n=$((n+1)); [[ -z "$(echo "$o" | tr -d '[:space:]')" || "$o" == 0 ]] || bad "$1: nested-only file was counted (got '$o')"
  d=$(fx); printf '%s\n%s\n' 'package pkg' "$4" >"$d/pkg/$5"
  o=$(count "$2" "$3" "$d")
  n=$((n+1)); [[ -n "$(echo "$o" | tr -d '[:space:]')" && "$o" != 0 ]] || bad "$1: real-tree file was NOT counted (got '$o')"
}

check property 'prop_n=$(grep -rho' prop_n 'func TestPropertyFoo(t *testing.T) {}' p_test.go
check benchmark 'bench_declared=$(grep -rh' bench_declared 'func BenchmarkFoo(b *testing.B) {}' b_test.go
check compat 'compat_files=$(grep -rl' compat_files '// uses x.golden' c_test.go

# MUTATION CASES: one planted change per copy of verify-standard.sh, fed back through PROBE_SRC; this very selftest
# must go RED (non-zero) on the mutant. PE_MUTANT=1 keeps the child from mutating again. An anchor not found
# exactly once FAILS loudly.
if [[ -z "${PE_MUTANT:-}" ]]; then
  pe_mutation() { # name old new want... : the child must exit EXACTLY 1 and its FAIL lines must contain every <want> (the dropped exclusion's own leak)
    local name="$1" out="$tmp/mut-$1.sh" rc w miss=""
    if ! OLD="$2" NEW="$3" SRC="$probe" OUT="$out" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$probe" "$out"; then
      bad "mutation $1: anchor not found exactly once"; return
    fi
    n=$((n+1))
    PE_MUTANT=1 PROBE_SRC="$out" bash "${BASH_SOURCE[0]}" >"$tmp/mo" 2>&1; rc=$?
    shift 3
    for w in "$@"; do grep -qF -- "$w" "$tmp/mo" || miss="$miss [$w]"; done
    if (( rc == 1 )) && [[ -z "$miss" ]]; then echo "MUTATION-RED: $name"; else bad "mutation $name not RED (child rc=$rc, wanted 1; missing FAIL text:${miss:- none}; first line: $(head -n1 "$tmp/mo" | cut -c1-120))"; fi
  }
  # 1. the nested-checkout exclusion (.claude/worktrees) dropped -> a nested-only file is counted
  pe_mutation worktrees-not-excluded 'PROBE_GREP_EXCLUDES=(--exclude-dir=.claude --exclude-dir=.git' 'PROBE_GREP_EXCLUDES=(--exclude-dir=.git' "FAIL -- property: nested-only file was counted" "FAIL -- benchmark: nested-only file was counted" "FAIL -- compat: nested-only file was counted (got './.claude/worktrees/x/pkg/c_test.go')" "FAIL (3)"
  # 2. the vendor exclusion dropped -> a vendored copy is counted
  pe_mutation vendor-not-excluded '--exclude-dir=node_modules --exclude-dir=vendor)' '--exclude-dir=node_modules)' "FAIL -- property: nested-only file was counted" "FAIL -- benchmark: nested-only file was counted" "FAIL -- compat: nested-only file was counted (got './vendor/v/c_test.go')" "FAIL (3)"
  # 3. the whole list emptied -> every family counts every nested file
  pe_mutation list-emptied 'PROBE_GREP_EXCLUDES=(--exclude-dir=.claude --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=vendor)' 'PROBE_GREP_EXCLUDES=(--exclude-dir=NOSUCHDIR)' "FAIL -- property: nested-only file was counted" "FAIL -- benchmark: nested-only file was counted (got '2')" "./.claude/worktrees/x/pkg/c_test.go" "./vendor/v/c_test.go" "FAIL (3)"
fi

if (( fails )); then echo "probe-excludes-selftest: FAIL ($fails)" >&2; exit 1; fi
echo "probe-excludes-selftest: OK -- $n case(s)"
