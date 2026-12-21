#!/usr/bin/env bash
# host-probe-selftest.sh -- a `probe:<name>` need in benchmarks/prepush-host-needs.tsv is decided by the exit status of scripts/host-probes/<name>.sh
# (a capability that is not a binary, e.g. the sqlite behaviour CI's runner has): a failing probe makes scripts/suite-stamp.sh check say
# `host-incapable probe:<name>` (exit 4, which the pre-push guard defers to CI by name); a passing probe, a removed row, or a missing probe script
# all fall back to the stamp (`missing` = the guard demands it). Fixture repo with the REAL suite-stamp.sh.
# Provenance: derived from the task "defer the three environment-dependent sqlite cases to CI on a host lacking the engine" of 2026-12-14.
# provenance: candidate; ttl: 2027-03-14; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[[ -f "$root/scripts/suite-stamp.sh" ]] || { echo "FAIL: missing suite-stamp.sh" >&2; exit 2; }
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT) ;; *) unset "$v" ;; esac; done
unset SUITE_STAMP_DIR
T="$(mktemp -d "${TMPDIR:-/tmp}/host-probe.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-84s %s\n' "$1" "$3"; else printf '  FAIL %-84s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED + 1)); fi; }
F="$T/f"; git init -q -b master "$F" || exit 2
cd "$F" || exit 2
mkdir -p scripts/host-probes benchmarks s
cp "$root/scripts/suite-stamp.sh" scripts/
printf '#!/usr/bin/env bash\nexit 0\n' > s/x-selftest.sh
printf '#!/usr/bin/env bash\nexit 1\n' > scripts/host-probes/lacking.sh
printf '#!/usr/bin/env bash\nexit 0\n' > scripts/host-probes/capable.sh
printf 's/x-selftest.sh\ts\n' > benchmarks/suite-inputs.tsv
git add -A && git commit -q -m base || exit 2
out() { bash scripts/suite-stamp.sh check s/x-selftest.sh 2>&1 | tr '\n' ' ' | sed 's/ $//'; echo " rc=${PIPESTATUS[0]}"; }
printf 's/x-selftest.sh\tprobe:lacking\n' > benchmarks/prepush-host-needs.tsv
check "a failing probe: host-incapable naming the probe (exit 4)" "host-incapable probe:lacking rc=4" "$(out)"
printf 's/x-selftest.sh\tprobe:capable\n' > benchmarks/prepush-host-needs.tsv
check "a passing probe: not incapable, falls to the stamp (missing = the guard demands it)" "missing rc=1" "$(out)"
: > benchmarks/prepush-host-needs.tsv
check "the row removed: the guard demands the suite again (missing, exit 1)" "missing rc=1" "$(out)"
printf 's/x-selftest.sh\tprobe:no-such-probe\n' > benchmarks/prepush-host-needs.tsv
check "a probe script that does not exist is incapable, never silently capable" "host-incapable probe:no-such-probe rc=4" "$(out)"
printf 's/x-selftest.sh\tprobe:capable\tzz-no-such-tool-for-this-host\n' > benchmarks/prepush-host-needs.tsv
check "a passing probe does not hide a missing binary in the same row" "host-incapable zz-no-such-tool-for-this-host rc=4" "$(out)"
# the REAL row and the REAL probe for the container-only scala suite (a developer host cannot stamp it: the suite refuses outside ps-ci / a GitHub runner)
scala=prod-new/modules/service-scala/scripts/tests/service-scala-a-selftest.sh
mkdir -p "${scala%/*}"; cp "$root/scripts/host-probes/ps-ci-container.sh" scripts/host-probes/; printf '#!/usr/bin/env bash\nexit 0\n' > "$scala"
printf '%s\t.\n' "$scala" >> benchmarks/suite-inputs.tsv
grep -F "$scala" "$root/benchmarks/prepush-host-needs.tsv" > benchmarks/prepush-host-needs.tsv
check "the real tsv carries a probe:ps-ci-container row for the scala selftest" "$scala	probe:ps-ci-container" "$(cat benchmarks/prepush-host-needs.tsv)"
want=1; [[ -e /.dockerenv ]] && want=0
check "ps-ci-container probe on a hosted runner (GITHUB_ACTIONS=true): capable" "0" "$(env GITHUB_ACTIONS=true bash scripts/host-probes/ps-ci-container.sh >/dev/null 2>&1; echo $?)"
check "ps-ci-container probe outside a runner: capable only inside a container (/.dockerenv)" "$want" "$(env GITHUB_ACTIONS=false bash scripts/host-probes/ps-ci-container.sh >/dev/null 2>&1; echo $?)"
if [[ $want -eq 1 ]]; then
  check "scala row on a host that is no container: host-incapable, the guard defers to CI" "host-incapable probe:ps-ci-container rc=4" "$(env GITHUB_ACTIONS=false bash scripts/suite-stamp.sh check "$scala" 2>&1 | tr '\n' ' ' | sed 's/ $//'; echo " rc=${PIPESTATUS[0]}")"
fi
: > benchmarks/prepush-host-needs.tsv
check "scala row removed: the guard demands the stamp again (missing, exit 1)" "missing rc=1" "$(env GITHUB_ACTIONS=false bash scripts/suite-stamp.sh check "$scala" 2>&1 | tr '\n' ' ' | sed 's/ $//'; echo " rc=${PIPESTATUS[0]}")"
for ex in prod-new/modules/service-elixir/scripts/tests/service-elixir-a-selftest.sh prod-new/modules/service-elixir/scripts/tests/service-elixir-b-selftest.sh; do
  check "the real tsv carries a probe:ps-ci-container row for the elixir selftest part ${ex##*elixir-}" "$ex	probe:ps-ci-container" "$(grep -F "$ex" "$root/benchmarks/prepush-host-needs.tsv")"
done
# MUTATION CASES: one planted change per COPY of suite-stamp.sh; the key fixture must go RED (the real gate says host-incapable, exit 4; the
# mutant does not, so the guard would demand a stamp the host can never make, or worse, accept a host that lacks the capability).
# A mutation whose anchor is not found exactly once, or that leaves the copy identical, FAILS loudly (no MUTATION-RED line for it).
sstamp="$root/scripts/suite-stamp.sh"
mutant() { # name old new needs-row : fixture = one needs row; real must say exit 4, the mutated copy must not
  local m="$F/scripts/mut-$1.sh" real=0 mut=0 rc o
  if ! OLD="$2" NEW="$3" SRC="$sstamp" OUT="$m" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$sstamp" "$m"; then
    CASES=$((CASES + 1)); FAILED=$((FAILED + 1)); echo "  FAIL [mutation $1]: anchor not found exactly once (or the mutant is identical to the original)"; return 0
  fi
  printf 's/x-selftest.sh\t%s\n' "$4" > benchmarks/prepush-host-needs.tsv
  bash scripts/suite-stamp.sh check s/x-selftest.sh >/dev/null 2>&1; rc=$?; [[ $rc -eq 4 ]] && real=1
  # the mutant lives INSIDE the fixture repo, so its dirname/.. is $F, never a shared temp dir; it must end in the EXACT stamp-missing outcome
  # (rc 1 and the word `missing`), so a mutant that crashes or fails to run is not RED
  o="$(bash "$m" check s/x-selftest.sh 2>&1 | tr '\n' ' ' | sed 's/ $//'; echo " rc=${PIPESTATUS[0]}")"; [[ "$o" == "missing rc=1" ]] && mut=1
  rm -f "$m"
  CASES=$((CASES + 1))
  if [[ $real -eq 1 && $mut -eq 1 ]]; then echo "MUTATION-RED: $1"; else FAILED=$((FAILED + 1)); echo "  FAIL [mutation $1 not RED] (real incapable=$real, mutant says exactly 'missing rc=1'=$mut)"; fi
}
# 1. a failing probe ignored -> a host lacking the capability is asked for a stamp it cannot make
mutant probe-failure-ignored 'bash "scripts/host-probes/${tool#probe:}.sh" >/dev/null 2>&1 ||' 'bash "scripts/host-probes/${tool#probe:}.sh" >/dev/null 2>&1 || true ||' 'probe:lacking'
# 2. a missing binary no longer checked -> a host without the tool is never marked incapable
mutant binary-check-dropped '*) command -v "$tool" >/dev/null 2>&1 ||' '*) true ||' 'zz-no-such-tool-for-this-host'
# 3. a probe script that does not exist treated as capable -> a typo in a probe name silently makes every host capable
mutant missing-probe-capable 'probe:*) bash "scripts/host-probes/${tool#probe:}.sh" >/dev/null' 'probe:*) [[ -f "scripts/host-probes/${tool#probe:}.sh" ]] || continue; bash "scripts/host-probes/${tool#probe:}.sh" >/dev/null' 'probe:no-such-probe'
echo "host-probe-selftest: $CASES cases, $FAILED failed"
[[ $FAILED -eq 0 ]]
