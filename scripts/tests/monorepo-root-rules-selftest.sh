#!/usr/bin/env bash
# shellcheck disable=SC2154  # the mutation cases use the sourced engine's variables
# monorepo-root-rules-selftest.sh -- the `rules` part of the monorepo-root suite (see lib/monorepo-root-fixture.sh: the shared
# setup, the helpers and every case; this file only names the part this process owns). Env, final line and exit status
# are the suite's: MOD_SRC=<dir>, PYTHON=, MONOREPO_LIVE=, NO_PNPM=; `<N> ok, <M> failed[, K skipped]`; 0 / 1 / 2.
# MUTATION CASES (called by the fixture lib just before its summary): one planted change per COPY of the gate (the assembled tree's
# own scripts/monorepo_check.py); the control tree must report the finding, the mutant tree must not. The anchor must match exactly once.
mr_mutant() { # <name> <old> <new> <fixture fn building a bad tree in $1> <finding pattern>
  local name="$1" old="$2" new="$3" fx="$4" pat="$5"; mri=$((${mri:-0} + 1)); local c="$tmp/mr$mri-ctl" m="$tmp/mr$mri" caught=0 mout mrc
  "$fx" "$c"; "$fx" "$m"
  grep -Eq -- "$pat" <<<"$(check "$c" 2>&1)" || { fail "control for mutant: $name" "the unmutated copy does not report $pat"; return 0; }
  "$py" -I -B -c 'import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
sys.exit(3) if s.count(old) != 1 or old == new else open(p, "w").write(s.replace(old, new, 1))' "$m/scripts/monorepo_check.py" "$old" "$new" \
    || { fail "mutant: $name" "anchor not found exactly once (or the mutant is identical to the original)"; return 0; }
  # the mutant must RUN to the gate's own clean verdict: rc 0 and "OK monorepo-settings-check", the finding absent (a crash or a syntax error is not a catch)
  mout="$(check "$m" 2>&1)"; mrc=$?
  [[ $mrc -eq 0 ]] && grep -Eq '^OK monorepo-settings-check' <<<"$mout" && ! grep -Eq -- "$pat" <<<"$mout" && caught=1
  if ((caught)); then pass "mutant: $name -> RED (control GREEN)"; echo "MUTATION-RED: $name"; else fail "mutant: $name" "the finding is still reported after the edit"; fi
}
fx_m_dep() { cp -R "$D" "$1"; sed -i.b 's|"typescript": "catalog:"|"typescript": "^7.0.2"|' "$1/packages/tokens/package.json"; rm "$1/packages/tokens/package.json.b"; }
fx_m_nolock() { cp -R "$D" "$1"; rm "$1/pnpm-lock.yaml"; }
fx_m_2lock() { cp -R "$D" "$1"; : > "$1/services/orders/pnpm-lock.yaml"; }
mr_mutations() {
  # 1. the non-catalog range finding dropped -> a pinned range in a manifest would pass
  mr_mutant "non-catalog-dep finding dropped" 'f.append((pf, ln, "non-catalog-dep", "%s %s: %r is not' '(lambda _: 0)((pf, ln, "non-catalog-dep", "%s %s: %r is not' fx_m_dep "non-catalog-dep .*\^7.0.2"
  # 2. the lockfile-missing finding dropped -> a workspace of JS packages with no lockfile would pass
  mr_mutant "lockfile-missing finding dropped" 'f.append(("pnpm-lock.yaml", 1, "lockfile-missing",' '(lambda _: 0)(("pnpm-lock.yaml", 1, "lockfile-missing",' fx_m_nolock "^pnpm-lock.yaml:1: lockfile-missing"
  # 3. the second-lockfile finding dropped -> a lockfile inside a unit would pass
  mr_mutant "second-lockfile finding dropped" 'f.append((os.path.relpath(p, root), 1, "second-lockfile",' '(lambda _: 0)((os.path.relpath(p, root), 1, "second-lockfile",' fx_m_2lock "^services/orders/pnpm-lock.yaml:1: second-lockfile"
}
export MR_PART="rules"
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/monorepo-root-fixture.sh"
