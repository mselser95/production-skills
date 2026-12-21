#!/usr/bin/env bash
# shellcheck disable=SC2154  # the mutation cases use the sourced engine's variables
# monorepo-root-tail-selftest.sh -- the `tail` part of the monorepo-root suite (see lib/monorepo-root-fixture.sh: the shared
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
fx_m_auditws() { cp -R "$D" "$1"; printf 'auditConfig:\n  ignoreCves:\n    - CVE-2026-1\n' >> "$1/pnpm-workspace.yaml"; }
fx_m_pnpmfield() { cp -R "$D" "$1"; jedit "$1/package.json" 'd["pnpm"] = {"overrides": {"left-pad": "1.3.0"}}'; }
mr_mutations() {
  # 1. the unknown-root-setting refusal dropped -> an auditConfig waiver in the workspace file would pass
  mr_mutant "root-settings key refusal dropped" 'f.append((wsfile, ln(k), "root-settings", "key %r is not allowed; the root accepts only' '(lambda _: 0)((wsfile, ln(k), "root-settings", "key %r is not allowed; the root accepts only' fx_m_auditws "root-settings key 'auditConfig' is not allowed"
  # 2. the refused-package-field finding dropped -> a pnpm.overrides block in package.json would pass
  mr_mutant "supply-override pnpm field dropped" 'f.append((pf, line_of(text, fld, fld), "supply-override",' '(lambda _: 0)((pf, line_of(text, fld, fld), "supply-override",' fx_m_pnpmfield "supply-override the .pnpm. field is refused"
}
export MR_PART="tail"
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/monorepo-root-fixture.sh"
