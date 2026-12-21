#!/usr/bin/env bash
# shellcheck disable=SC2154  # the mutation cases at the end use the sourced engine's variables
# monorepo-root-matrix-selftest.sh -- the `matrix` part of the monorepo-root suite (see lib/monorepo-root-fixture.sh: the shared
# setup, the helpers and every case; this file only names the part this process owns). Env, final line and exit status
# are the suite's: MOD_SRC=<dir>, PYTHON=, MONOREPO_LIVE=, NO_PNPM=; `<N> ok, <M> failed[, K skipped]`; 0 / 1 / 2.
export MR_PART="matrix"
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/monorepo-root-fixture.sh"
# MUTATION CASES (appended after the part's own run, which leaves $B, $tmp, $ok and $bad in this shell): one planted change per COPY of the
# check; the key fixture must go RED (the real check refuses it, the mutated copy accepts it). A mutation whose anchor is not found exactly once,
# or that leaves the copy identical, FAILS loudly (no MUTATION-RED line for it).
mr_rc=$?
mutant() { # mutant <name> <check old> <check new> <fixture command run in the tree root>
  local nm="$1" r="$tmp/mr-$1" m="$tmp/mm-$1" real=0 mut=0
  rm -rf "$r" "$m"; cp -R "$B" "$r"; cp -R "$B" "$m"
  if ! OLD="$2" NEW="$3" F="$m/scripts/monorepo_check.py" "$py" -I -c '
import os,sys
f=os.environ["F"]; s=open(f).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
t=s.replace(o,os.environ["NEW"])
if t==s: sys.exit(3)
open(f,"w").write(t)'; then
    fail "mutation $nm" "anchor not found exactly once (or the mutant is identical to the original)"; return 0
  fi
  (cd "$r" && eval "$4") && (cd "$m" && eval "$4") || { fail "mutation $nm" "the fixture did not apply"; return 0; }
  check "$r" >/dev/null 2>&1 || real=1
  check "$m" >/dev/null 2>&1 && mut=1
  if [[ $real -eq 1 && $mut -eq 1 ]]; then pass "mutation $nm: the real check refuses the fixture, the mutant accepts it"; echo "MUTATION-RED: $nm"
  else fail "mutation $nm not RED" "real refuses=$real, mutant accepts=$mut: $(check "$m" 2>&1 | head -c 200)"; fi
}
# 1. the stray package.json refusal dropped -> a package.json outside apps/* and packages/* would pass
mutant stray-package-json-dropped 'if low == "package.json" and cur not in pkg_dirs:' 'if False:' 'mkdir -p packages/a/sub && printf "{\"name\":\"s\"}\n" > packages/a/sub/package.json'
# 2. the unknown-key refusal dropped -> an invented key in a workspace manifest would pass
mutant pkg-key-allow-list-dropped 'elif fld not in allowed:' 'elif False:' 'jedit packages/a/package.json "d[\"inventedKey\"] = 1"'
rm -rf "$tmp"/mr-* "$tmp"/mm-*
summary="$ok ok, $bad failed"; [[ $skipped -gt 0 ]] && summary+=", $skipped skipped"; echo "$summary"
[[ $mr_rc -eq 0 && $bad -eq 0 ]]
