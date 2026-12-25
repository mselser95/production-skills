#!/usr/bin/env bash
# prepush-guard-selftest.sh -- the pre-push hook blocks each of the six failures that turned master red on 2026-12-12, and lets a clean push through.
# provenance: candidate; ttl: 2027-03-12; pinning: true
# Hermetic: a scratch git repo with the REAL .githooks/pre-push, scripts/prepush-guard.sh, scripts/prepush-registry.sh and
# scripts/hooks-installed-check.sh, STUB checks at the paths the guard calls (the real checks are tested by their own suites and were
# run for real on scratch branches, see notes/cycles/2026-12-12-prepush-guard.md), and a LOCAL bare remote. Every case commits with
# --no-verify (the commit hook is not what is under test) and runs a real `git push`: the hook is the only thing that can stop it.
# Each blocking case has a control (the same change done right pushes), so a RED is the guard's verdict and not a broken fixture.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
unset PREPUSH_RED_MASTER   # the fix-forward landing exports it for ITS push; the red-master cases below must not inherit it (they set it per case)
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# run from inside a git hook, GIT_DIR and friends are exported: a fixture repo must never see them
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT) ;; *) unset "$v" ;; esac; done
unset PREPUSH_SKILLWEIGHT PREPUSH_HEAVY PREPUSH_SUITE_BUDGET PREPUSH_IN_WT LINT_SEVERITY CI GITHUB_ACTIONS
T=$(mktemp -d "${TMPDIR:-/tmp}/prepush-guard-selftest.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
mkdir "$T/tmp" "$T/fx" || exit 2
export TMPDIR="$T/tmp" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
CASES=0; FAILED=0
# PyYAML shims, so the suite is the same on a host with and without it: yespy answers `import yaml` ok, nopy fails it
REALPY=$(command -v python3 || echo /usr/bin/python3)
mkdir -p "$T/nopy" "$T/yespy"
printf '#!/bin/sh\nexit 1\n' > "$T/nopy/python3"
printf '#!/bin/sh\n[ "$1 $2" = "-c import yaml" ] && exit 0\nexec %s "$@"\n' "$REALPY" > "$T/yespy/python3"
chmod +x "$T/nopy/python3" "$T/yespy/python3"
export PATH="$T/yespy:$PATH"
export PORTAB_REAL="$root/_shared/probes/bash-portability-selftest.sh"
check() { CASES=$((CASES+1)); if [ "$2" = "$3" ]; then printf '  ok   %-84s %s\n' "$1" "$3"
  else printf '  FAIL %-84s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED+1)); fi; }
has() { grep -qF -e "$2" "$1" && echo yes || echo no; }

F="$T/fx/repo"; R="$T/fx/remote.git"
git init -q --bare "$R" && git init -q -b master "$F" || exit 2
cd "$F" || exit 2
git config core.hooksPath .githooks
mkdir -p prod-x _shared/probes prod-new/template/scripts .githooks scripts/tests benchmarks _shared/probes prod-new/template notes
cp "$root/scripts/prepush-hygiene.sh" scripts/; cp "$root/.githooks/pre-push" .githooks/; cp "$root/scripts/prepush-guard.sh" "$root/scripts/prepush-registry.sh" "$root/scripts/hooks-installed-check.sh" scripts/
cp "$root/.githooks/pre-push" .githooks/pre-commit   # the file must exist and be executable for the install check
# stub of the skill-weight probe: only the 500-line ceiling (the real probe has its own selftest)
cat > _shared/probes/skill-weight.sh <<'X'
#!/usr/bin/env bash
for f in */SKILL.md; do [ "$(wc -l < "$f")" -le 500 ] || { echo "skill-weight: FAIL $f has more than 500 lines"; exit 1; }; done
X
chmod +x _shared/probes/skill-weight.sh
seq 1 100 > prod-x/SKILL.md
cp "$root/prod-new/template/scripts/gate-hygiene-fitness.sh" prod-new/template/scripts/
chmod +x .githooks/* scripts/*.sh
# stubs at the paths the guard calls
cat > scripts/evidence-record.sh <<'X'
#!/usr/bin/env bash
GATES=(
  "gx|bash scripts/gx.sh"
)
[ "$1 $2" = "--list suites" ] && { ls scripts/tests/*-selftest.sh _shared/probes/*-selftest.sh 2>/dev/null; exit 0; }; exit 2
X
printf '#!/usr/bin/env python3\nimport sys\nprint("counts: ok")\n' > scripts/counts.py
cat > _shared/probes/bash-portability-selftest.sh <<'X'
#!/usr/bin/env bash
# stub of the EMPTYARR rule: an expansion of "${items[@]}" where items=() is assigned in the same file
[ "${1:-}" = --files ] && exec env BASH32_ROOT="$PWD" bash "$PORTAB_REAL" "$@"   # the guard's changed-files gate runs the REAL checker (its own suite tests the rules)
bad=$(grep -l '"${items\[@\]}"' _shared/probes/*.sh 2>/dev/null | grep -v bash-portability-selftest || true)
[ -z "$bad" ] || { echo "FAIL EMPTYARR: $bad"; exit 1; }
X
cat > scripts/template-digest.sh <<'X'
#!/usr/bin/env bash
[ "$(cksum < prod-new/template/f)" = "$(cat prod-new/template/.digest)" ] || { echo "template-digest: STALE"; exit 1; }
X
cat > scripts/tests/assemble-multi-unit-selftest.sh <<'X'
#!/usr/bin/env bash
[ "$(cksum < prod-new/template/f)" = "$(cat scripts/tests/golden.txt)" ] || { echo "FAIL golden differs from the template"; exit 1; }
X
printf '#!/usr/bin/env bash\ngrep -q "ANCHOR-TEXT" scripts/target.sh || { echo "FAIL patch target is not in the gate"; exit 1; }\n' > scripts/tests/reads-selftest.sh
printf '#!/usr/bin/env bash\ngrep -q "EXCEPT-TABLE" scripts/parsed.sh || { echo "FAIL parser lost the table"; exit 1; }\n' > scripts/tests/parity-selftest.sh
printf '#!/usr/bin/env bash\ngrep -q . scripts/heavy-input.sh\n' > scripts/tests/heavy-selftest.sh
printf '#!/usr/bin/env bash\n[ -z "${GIT_DIR:-}" ] || { echo "FAIL the suite sees the hook GIT_DIR=$GIT_DIR"; exit 1; }\n' > scripts/tests/env-selftest.sh
printf '#!/usr/bin/env bash\n:\n' > scripts/envprobe.sh
printf '#!/usr/bin/env bash\necho ANCHOR-TEXT\n' > scripts/target.sh; printf '#!/usr/bin/env bash\n# EXCEPT-TABLE\n' > scripts/parsed.sh; printf '#!/usr/bin/env bash\necho heavy\n' > scripts/heavy-input.sh
echo v1 > prod-new/template/f; cksum < prod-new/template/f > prod-new/template/.digest; cp prod-new/template/.digest scripts/tests/golden.txt
S=scripts/tests
printf '%s\t10\n' $S/assemble-multi-unit-selftest.sh $S/reads-selftest.sh $S/parity-selftest.sh _shared/probes/bash-portability-selftest.sh > benchmarks/selftest-weights.tsv
printf '%s\t999\n' $S/heavy-selftest.sh >> benchmarks/selftest-weights.tsv
printf '%s\t10\n' $S/env-selftest.sh >> benchmarks/selftest-weights.tsv
printf '%s\t.\n' $S/assemble-multi-unit-selftest.sh $S/parity-selftest.sh _shared/probes/bash-portability-selftest.sh > benchmarks/suite-inputs.tsv
printf '%s\tscripts/target.sh\n%s\tscripts/heavy-input.sh\n' $S/reads-selftest.sh $S/heavy-selftest.sh >> benchmarks/suite-inputs.tsv
printf '%s\tscripts/parsed.sh\n%s\tscripts/envprobe.sh\n' $S/parity-selftest.sh $S/env-selftest.sh > benchmarks/prepush-extra-inputs.tsv
printf '%s\t.\n' $S/env-selftest.sh >> benchmarks/suite-inputs.tsv
# a `@gate` row (a gate of evidence-record.sh run when its input changes) and one naming a gate that does not exist
printf '@gate\tgx\tscripts/gxin.txt\n@gate\tghost\tscripts/ghostin.txt\n' >> benchmarks/prepush-extra-inputs.tsv
printf '#!/usr/bin/env bash\necho ran >> "${GXMARK:-/dev/null}"\ngrep -q good scripts/gxin.txt || { echo "FAIL gx: input is not good"; exit 1; }\n' > scripts/gx.sh
echo good > scripts/gxin.txt; echo x > scripts/ghostin.txt
{ echo '| selftest | cases |'; echo '|---|---|'
  for b in assemble-multi-unit reads parity heavy env; do echo "| \`$b-selftest.sh\` | 3 |"; done
  echo '| `bash-portability-selftest.sh` | 3 |'; echo '| **total** | **18** |'; } > benchmarks/mutation-baseline.md
echo base > notes/n.md
git add -A && git commit -q --no-verify -m base || exit 2
git remote add origin "$R" && git push -q --no-verify origin master || exit 2

# case NAME: a branch off master, the change done by the caller's function, committed --no-verify, then a real `git push` of it
try() { # NAME CHANGEFN [ENV=VAL...]: prints the push rc; output in $T/out.NAME
  local n="$1" fn="$2"; shift 2
  git checkout -q -b "b-$n" master; "$fn"; git add -A; git commit -q --no-verify -m "$n"
  env "$@" git push origin "HEAD:refs/heads/b-$n" > "$T/out.$n" 2>&1; echo $? > "$T/rc.$n"; git checkout -q master
}
rc() { cat "$T/rc.$1"; }
# --- the changes
ch_clean() { echo more >> notes/n.md; }
ch_suite() { printf '#!/usr/bin/env bash\necho changed-away\n' > scripts/target.sh; }                    # 1: a suite that reads the file anchors text the change removed
ch_template_bad() { echo v2 > prod-new/template/f; cksum < prod-new/template/f > prod-new/template/.digest; }   # 2: golden NOT regenerated
ch_template_ok() { ch_template_bad; cp prod-new/template/.digest scripts/tests/golden.txt; }
ch_parser() { printf '#!/usr/bin/env bash\n# renamed\n' > scripts/parsed.sh; }                            # 3: a parser reads another script's text (unmeasured `.` row + extra row)
ch_emptyarr() { printf '#!/usr/bin/env bash\nset -u\nitems=()\nfor i in "${items[@]}"; do echo "$i"; done\n' > _shared/probes/new.sh; }   # 4
ch_selftest_bare() { printf '#!/usr/bin/env bash\necho ok\n' > scripts/tests/zz-selftest.sh; }                    # 5: no registry rows
ch_selftest_rows() { ch_selftest_bare; printf 'scripts/tests/zz-selftest.sh\t10\n' >> benchmarks/selftest-weights.tsv
  printf 'scripts/tests/zz-selftest.sh\t.\n' >> benchmarks/suite-inputs.tsv
  { grep -v 'total' benchmarks/mutation-baseline.md; echo '| `zz-selftest.sh` | 1 |'; echo '| **total** | **19** |'; } > "$T/m.md"; cp "$T/m.md" benchmarks/mutation-baseline.md; }
ch_selftest_badtotal() { ch_selftest_rows; sed -i.bak 's/\*\*19\*\*/**99**/' benchmarks/mutation-baseline.md; rm -f benchmarks/mutation-baseline.md.bak; }
ch_lint() { printf '#!/usr/bin/env bash\ncd /tmp\necho hi\n' > scripts/zz-lint.sh; }                                   # 6: shellcheck warning
ch_lint_ok() { printf '#!/usr/bin/env bash\ncd /tmp || exit 1\necho hi\n' > scripts/zz-lint.sh; }
ch_pipe() { printf '#!/usr/bin/env bash\nset -uo pipefail\nprintf "a\\n" | grep -q a\necho fin\n' > scripts/zz-pipe.sh; }                       # 7: GREPQ-UNDER-PIPEFAIL (the guard's own first bug)
ch_pipe_ok() { printf '#!/usr/bin/env bash\nset -uo pipefail\nout=$(printf "a\\n" || true)\n[[ -n "$out" ]] && echo fin\n' > scripts/zz-pipe.sh; }
ch_heavy() { printf '#!/usr/bin/env bash\necho heavier\n' > scripts/heavy-input.sh; }

ch_sw_big() { seq 1 502 > prod-x/SKILL.md; }
ch_sw_ok() { seq 1 500 > prod-x/SKILL.md; }
try swbig ch_sw_big;               check "SKILL.md over 500 lines: BLOCKED by skill-weight" "1 yes" "$(rc swbig) $(has "$T/out.swbig" 'FAIL  skill-weight')"
try swok ch_sw_ok;                 check "SKILL.md at the ceiling (500): allowed, skill-weight ran" "0 yes" "$(rc swok) $(has "$T/out.swok" 'ok    skill-weight')"
try swnopy ch_sw_ok PATH="$T/nopy:$PATH"; check "no PyYAML: refused (exit 2 from the guard, push blocked), says so" "1 yes" "$(rc swnopy) $(has "$T/out.swnopy" 'skill-weight not run: PyYAML missing')"
try swskip ch_sw_ok PATH="$T/nopy:$PATH" PREPUSH_SKILLWEIGHT=skip; check "no PyYAML + PREPUSH_SKILLWEIGHT=skip: allowed, says NOT RUN" "0 yes" "$(rc swskip) $(has "$T/out.swskip" 'skill-weight NOT RUN')"

try clean ch_clean;                check "clean push (a notes file): allowed" 0 "$(rc clean)"
check "clean push: the guard says so" yes "$(has "$T/out.clean" 'push allowed')"

try suite ch_suite;                check "1 a suite reads the changed file and fails: push BLOCKED" 1 "$(rc suite)"
check "1 names the suite and the command to reproduce it" yes "$(has "$T/out.suite" 'reproduce: bash scripts/tests/reads-selftest.sh')"
check "1 prints the failing line of the suite" yes "$(has "$T/out.suite" 'patch target is not in the gate')"
check "1 it is the suite that blocks, not the lint (the changed file is clean shell)" no "$(has "$T/out.suite" 'FAIL  shellcheck')"
check "1 control: the suite that does NOT read the file is not what blocks (parity suite not run)" no "$(has "$T/out.suite" 'parity-selftest.sh')"

try tpl_bad ch_template_bad;       check "2 template edited, assemble golden not regenerated: push BLOCKED" 1 "$(rc tpl_bad)"
check "2 names the assemble golden check and how to reproduce it" yes "$(has "$T/out.tpl_bad" 'reproduce: bash scripts/tests/assemble-multi-unit-selftest.sh')"
try tpl_ok ch_template_ok;         check "2 control: template edited AND digest + golden regenerated: allowed" 0 "$(rc tpl_ok)"

try parser ch_parser;              check "3 a parser's input script changed (unmeasured suite, extra-inputs row): push BLOCKED" 1 "$(rc parser)"
check "3 names the parity suite" yes "$(has "$T/out.parser" 'reproduce: bash scripts/tests/parity-selftest.sh')"

try emptyarr ch_emptyarr;          check "4 unguarded empty array in new shell code: push BLOCKED by the portability check" 1 "$(rc emptyarr)"
check "4 names the bash-portability selftest" yes "$(has "$T/out.emptyarr" 'reproduce: bash _shared/probes/bash-portability-selftest.sh')"

try bare ch_selftest_bare;         check "5 new selftest without registry rows: push BLOCKED" 1 "$(rc bare)"
check "5 names the missing weights row" yes "$(has "$T/out.bare" 'MISSING weights row: scripts/tests/zz-selftest.sh')"
check "5 names the missing suite-inputs row" yes "$(has "$T/out.bare" 'MISSING suite-inputs row: scripts/tests/zz-selftest.sh')"
check "5 names the missing mutation-baseline row" yes "$(has "$T/out.bare" 'MISSING mutation-baseline row')"
try rows ch_selftest_rows;         check "5 control: the same selftest WITH its three rows and the total: allowed" 0 "$(rc rows)"
try badtotal ch_selftest_badtotal; check "5 the baseline total not equal to its rows: push BLOCKED" 1 "$(rc badtotal)"
check "5 says the total is wrong" yes "$(has "$T/out.badtotal" 'MISMATCH benchmarks/mutation-baseline.md')"

if command -v shellcheck >/dev/null 2>&1; then
  try lint ch_lint;                check "6 a shellcheck warning in a changed script: push BLOCKED" 1 "$(rc lint)"
  check "6 names the finding and the shellcheck command" yes "$(has "$T/out.lint" 'SC2164')"
  try lint_ok ch_lint_ok;          check "6 control: the fixed script is allowed" 0 "$(rc lint_ok)"
else printf '  skip  6 shellcheck cases: shellcheck is not installed\n'; fi

ch_env() { printf '#!/usr/bin/env bash\n: changed\n' > scripts/envprobe.sh; }
try env ch_env GIT_DIR="$F/.git";                    check "a suite the guard runs from a hook does not see the hook's GIT_DIR: allowed" "0 yes" "$(rc env) $(has "$T/out.env" 'push allowed')"

# 8 tmp-hygiene (2026-12-24, master 7f5ee6dc): a template-less temp-dir call in a changed shell is what `make lint`'s tmp-hygiene-check.py flags; the guard must run it too
ch_mkt_setup() { cp "$root/scripts/tmp-hygiene-check.py" scripts/; : > scripts/tmp-hygiene-allow.tsv; python3 -I scripts/tmp-hygiene-check.py --keys > scripts/tmp-hygiene-baseline.tsv; }   # the fixture's own scripts are the baseline: only the NEW file can be a new finding
MKT='mk''temp'   # spelled in two parts: this file is itself scanned by tmp-hygiene-check.py
ch_mkt() { ch_mkt_setup; printf '#!/usr/bin/env bash\nd=$(%s -d)\necho "$d"\n' "$MKT" > scripts/zz-mk.sh; }
ch_mkt_ok() { ch_mkt_setup; printf '#!/usr/bin/env bash\nd=$(%s -d "${TMPDIR:-/var/tmp}/x.XXXXXX")\necho "$d"\n' "$MKT" > scripts/zz-mk.sh; }
try mk ch_mkt;                  check "8 a staged shell with a template-less temp-dir call: push BLOCKED by tmp-hygiene" "1 yes" "$(rc mk) $(has "$T/out.mk" 'FAIL  tmp-hygiene')"   # MUT:tmphygiene
check "8 names the finding and the command to reproduce it" "yes yes" "$(has "$T/out.mk" 'without a template') $(has "$T/out.mk" 'reproduce: python3 -I scripts/tmp-hygiene-check.py')"
try mk_ok ch_mkt_ok;            check "8 control: the templated temp dir is allowed" 0 "$(rc mk_ok)"

try pipe ch_pipe;                  check "7 grep -q at the end of a pipeline under pipefail: push BLOCKED by prepush-hygiene (portable; gate-hygiene is blind on a Mac)" 1 "$(rc pipe)"
check "7 names the rule and the gate command" "yes yes" "$(has "$T/out.pipe" 'GREPQ-UNDER-PIPEFAIL') $(has "$T/out.pipe" 'reproduce: bash scripts/prepush-hygiene.sh scripts/zz-pipe.sh')"
try pipe_ok ch_pipe_ok;            check "7 control: the captured-variable form is allowed" 0 "$(rc pipe_ok)"

try heavy ch_heavy;                check "heavy: suites over the budget are listed and the push is BLOCKED" 1 "$(rc heavy)"
check "heavy: the message says the suite is over the budget and names PREPUSH_HEAVY=ok" "yes yes" "$(has "$T/out.heavy" 'over the 120s budget') $(has "$T/out.heavy" 'PREPUSH_HEAVY=ok')"
git checkout -q master; git checkout -q -b b-heavy2 master; ch_heavy; git add -A; git commit -q --no-verify -m h2
PREPUSH_HEAVY=ok git push origin HEAD:refs/heads/b-heavy2 > "$T/out.heavy2" 2>&1; echo $? > "$T/rc.heavy2"; git checkout -q master
check "heavy: PREPUSH_HEAVY=ok skips them (and says so): allowed" "0 yes" "$(rc heavy2) $(has "$T/out.heavy2" 'SKIPPING 1 suite')"

# a pushed sha that is NOT the checked-out HEAD is the one judged (a throwaway worktree), and a dirty tree does not hide a bad commit
git checkout -q -b b-offhead master; ch_suite; git add -A; git commit -q --no-verify -m off; git checkout -q master
git push origin b-offhead:refs/heads/b-offhead > "$T/out.off" 2>&1; echo $? > "$T/rc.off"
check "pushing a branch that is not checked out is judged on ITS content: BLOCKED" 1 "$(rc off)"
echo 'echo dirty' > scripts/target.sh
git push origin master:refs/heads/b-dirty > "$T/out.dirty" 2>&1; echo $? > "$T/rc.dirty"; git checkout -q -- scripts/target.sh
check "a dirty working tree does not make a clean pushed commit fail (judged on the commit)" 0 "$(rc dirty)"

# @gate rows: the gate a data row names runs when its input changes (the recall fix of 2026-12-12)
ch_gate_bad() { echo bad > scripts/gxin.txt; }
ch_gate_ok() { echo good > scripts/gxin.txt; echo more >> scripts/gxin.txt; }
ch_gate_ghost() { echo y > scripts/ghostin.txt; }
try gbad ch_gate_bad;              check "@gate row: the gate's input changed and the gate fails: push BLOCKED, the gate is named" "1 yes" "$(rc gbad) $(has "$T/out.gbad" 'FAIL  gate-gx')"
try gok ch_gate_ok;                check "@gate row control: the same input changed and the gate passes: allowed, the gate ran" "0 yes" "$(rc gok) $(has "$T/out.gok" 'ok    gate-gx')"
try gnot ch_clean;                 check "@gate row: an unrelated change does not run the gate" "0 no" "$(rc gnot) $(has "$T/out.gnot" 'gate-gx')"
try gghost ch_gate_ghost;          check "@gate row naming a gate evidence-record does not list: push BLOCKED, says so (a mapping that selects nothing)" "1 yes" "$(rc gghost) $(has "$T/out.gghost" 'is not a gate of scripts/evidence-record.sh')"
GXMARK="$T/gxmark" bash scripts/prepush-guard.sh --plan --base master --head b-gbad > "$T/out.plan" 2>&1; echo $? > "$T/rc.plan"
check "--plan: exit 0, names the gate and an estimate, and RUNS nothing (the gate left no mark)" "0 yes yes no" "$(rc plan) $(has "$T/out.plan" 'select	job	gate-gx') $(has "$T/out.plan" 'estimate	') $([ -e "$T/gxmark" ] && echo yes || echo no)"

# --- red master (2026-12-13): a push onto a master whose newest concluded CI run is a failure is refused, unless it says it is the fix
git checkout -q master; echo m2 > notes/m2.md; git add -A; git commit -q --no-verify -m m2; git push -q --no-verify origin master || exit 2
M2=$(git rev-parse HEAD); M1=$(git rev-parse HEAD^)
cat > "$T/ci-stub.sh" <<'X'
#!/usr/bin/env bash
# stub of scripts/ci-status.sh: `conclusion <sha>` answers from $CI_TSV ("<sha> <state>" lines), else `unknown`
[ "$1" = conclusion ] || exit 64
s=$(awk -v k="$2" '$1 == k {print $2}' "$CI_TSV"); echo "${s:-unknown}"
# the REAL exit-code contract (ci-status.sh header): 0 success, 1 concluded but not success, 2 pending, 3 no run for the sha
case "${s:-unknown}" in success) exit 0 ;; pending) exit 2 ;; unknown) exit 3 ;; *) exit 1 ;; esac
X
chmod +x "$T/ci-stub.sh"; cp "$T/ci-stub.sh" "$T/ci-stub.sh.real"
ci() { printf '%s\n' "$@" > "$T/ci.tsv"; }   # ci "<sha> <state>" ...
RM="PREPUSH_CI_STATUS=$T/ci-stub.sh CI_TSV=$T/ci.tsv"
ci "$M2 failure"
try red1 ch_clean $RM;             check "red master (tip failed): push REFUSED, names the red sha" "1 yes yes" "$(rc red1) $(has "$T/out.red1" 'REFUSED') $(has "$T/out.red1" "${M2:0:8}")"
try red2 ch_clean $RM PREPUSH_RED_MASTER=fix; check "red master + PREPUSH_RED_MASTER=fix: the fix-forward push goes through, loudly" "0 yes" "$(rc red2) $(has "$T/out.red2" 'fix-forward')"
ci "$M2 success"
try red3 ch_clean $RM;             check "green master control: the same push is allowed" "0 no" "$(rc red3) $(has "$T/out.red3" 'REFUSED')"
ci "$M2 cancelled" "$M1 failure"
try red4 ch_clean $RM;             check "tip cancelled, the commit below it red: the walk passes the cancelled run and REFUSES" "1 yes" "$(rc red4) $(has "$T/out.red4" "${M1:0:8}")"
ci "$M2 pending" "$M1 failure"
try red4p ch_clean $RM;            check "tip pending, below it red: refused too (no concluded run newer than the red one)" "1" "$(rc red4p)"
ci "$M2 success" "$M1 failure"
try red5 ch_clean $RM;             check "tip green over an older red: allowed (the red is fixed)" "0" "$(rc red5)"
ci "$M2 failure"
try red6 ch_clean $RM PREPUSH_RED_WALK=0; check "PREPUSH_RED_WALK=0 reads nothing: allowed (the bound is real)" "0" "$(rc red6)"
ci "$M2 failure"
try red7 ch_clean PREPUSH_CI_STATUS=$T/none.sh CI_TSV=$T/ci.tsv; check "ci-status unreadable: fails OPEN (CI is the net), push allowed" "0" "$(rc red7)"
try red8 ch_clean $RM CI=true;     check "under CI the check is skipped" "0" "$(rc red8)"
rm -f "$T/ci.tsv"; printf '#!/usr/bin/env bash\necho unknown\nexit 3\n' > "$T/ci-stub.sh"
try red9 ch_clean $RM;             check "ci-status knows nothing about the tip: allowed" "0" "$(rc red9)"
git checkout -q master
# merge-landed tips (2026-12-14, 790e5e1d / 4c06e508 / 09a0f053): an agent merges origin/master INTO its branch and pushes that merge, so the
# tip's FIRST parent is the agent's branch commit (no master CI run) and the red master tip is its SECOND parent. A first-parent walk never sees it.
cp "$T/ci-stub.sh" "$T/ci-stub.sh.keep"
cp "$T/ci-stub.sh.real" "$T/ci-stub.sh"  # the contract-honouring stub again (red9 replaced it)
echo r > notes/r.md; git add -A; git commit -q --no-verify -m R; git push -q --no-verify origin master || exit 2
RR=$(git rev-parse HEAD)
git checkout -q -b tb "$M1"; echo b > notes/b.md; git add -A; git commit -q --no-verify -m B; BB=$(git rev-parse HEAD)
git merge -q --no-edit master; TT=$(git rev-parse HEAD); git push -q --no-verify origin "tb:refs/heads/master" || exit 2
git checkout -q master; git merge -q --ff-only tb; git branch -q -D tb
[ "$(git rev-parse HEAD^1)" = "$BB" ] && [ "$(git rev-parse HEAD^2)" = "$RR" ] || { echo "fixture: tip is not the merge shape" >&2; exit 2; }
ci "$RR failure"
try mp1 ch_clean $RM;              check "merge-landed tip: the red commit is the SECOND parent, the first is a run-less branch commit: push REFUSED, names the red sha" "1 yes yes" "$(rc mp1) $(has "$T/out.mp1" 'REFUSED') $(has "$T/out.mp1" "${RR:0:8}")"
ci "$TT pending" "$RR failure"
try mp2 ch_clean $RM;              check "same, the tip's own run still pending: REFUSED" "1" "$(rc mp2)"
try mp3 ch_clean $RM PREPUSH_RED_MASTER=fix; check "same + PREPUSH_RED_MASTER=fix: the fix-forward push goes through" "0 yes" "$(rc mp3) $(has "$T/out.mp3" 'fix-forward')"
ci "$RR success"
try mp4 ch_clean $RM;              check "control: the second-parent commit is green: allowed" "0" "$(rc mp4)"
ci "$TT success" "$RR failure"
try mp5 ch_clean $RM;              check "control: the merge tip is green over the red second parent (fixed): allowed" "0" "$(rc mp5)"
# the verdict FLIPS while the suites run (2026-12-14, 8416ba9b: failure at 09:03:01Z, push created 09:03:57Z): the START check sees the tip pending,
# the END check (a fresh read: CI_STATUS_TTL=0) sees failure. The stub counts its calls on the tip in a file and uses the real exit codes.
cat > "$T/ci-flip.sh" <<'X'
#!/usr/bin/env bash
# `conclusion <sha>`: for $FLIP_SHA the n-th call answers the n-th word of $FLIP_SEQ (the last one repeats); others: unknown (exit 3)
[ "$1" = conclusion ] || exit 64
echo "${CI_STATUS_TTL:-unset}" >> "$FLIP_LOG"
if [ "$2" != "$FLIP_SHA" ]; then echo unknown; exit 3; fi
n=$(( $(cat "$FLIP_CNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FLIP_CNT"
set -- $FLIP_SEQ; eval "s=\${$n:-\${$#}}"
echo "$s"
case "$s" in success) exit 0 ;; pending) exit 2 ;; *) exit 1 ;; esac
X
chmod +x "$T/ci-flip.sh"
FL="PREPUSH_CI_STATUS=$T/ci-flip.sh FLIP_SHA=$M2 FLIP_CNT=$T/flip.cnt FLIP_LOG=$T/flip.log"
rm -f "$T/flip.cnt" "$T/flip.log"
try flip1 ch_clean $FL "FLIP_SEQ=pending failure"
check "verdict flips pending -> failure while the suites run: REFUSED at the END check, not the start" "1 yes yes no" "$(rc flip1) $(has "$T/out.flip1" 'REFUSED at the end check') $(has "$T/out.flip1" "${M2:0:8}") $(has "$T/out.flip1" 'REFUSED at the start check')"
check "the start check kept the default 60 s TTL, the end check forced a fresh read (CI_STATUS_TTL=0)" "60 0" "$(head -n1 "$T/flip.log") $(tail -n1 "$T/flip.log")"
rm -f "$T/flip.cnt"
try flip2 ch_clean $FL "FLIP_SEQ=pending pending"
check "stays pending through both checks: allowed" "0 no" "$(rc flip2) $(has "$T/out.flip2" 'REFUSED')"
rm -f "$T/flip.cnt"
try flip3 ch_clean $FL "FLIP_SEQ=failure failure"
check "red at the start: refused at the START check (fail fast)" "1 yes" "$(rc flip3) $(has "$T/out.flip3" 'REFUSED at the start check')"
rm -f "$T/flip.cnt"
try flip4 ch_clean $FL PREPUSH_RED_MASTER=fix "FLIP_SEQ=pending failure"
check "fix-forward env: the end check lets a fix through too" "0 no" "$(rc flip4) $(has "$T/out.flip4" 'REFUSED')"

# a stale local origin/master: the remote moved to a red tip the clone has not fetched; the guard fetches first
echo s > notes/s.md; git add -A; git commit -q --no-verify -m S; git push -q --no-verify "$R" HEAD:refs/heads/master || exit 2
SS=$(git rev-parse HEAD); git update-ref refs/remotes/origin/master "$TT"; ci "$SS failure"
try mp6 ch_clean $RM;              check "stale local origin/master (the remote tip is red, never fetched): the guard fetches first and REFUSES" "1 yes" "$(rc mp6) $(has "$T/out.mp6" "${SS:0:8}")"
mv "$T/ci-stub.sh.keep" "$T/ci-stub.sh"
# CONTRACT: the guard against the REAL scripts/ci-status.sh (fixture cache, fixed clock, no gh call), not a stub. The stub above can only
# agree with the guard; this goes RED if ci-status changes its exit code or word for a failure/pending, or the guard stops reading it right.
# (2026-12-14: the guard's `|| st=""` under pipefail dropped the word `failure` because the real script exits 1 with it; the old stub exited 0.)
rcache() { # RUNS-JSON-ARRAY: a fresh 700 cache dir holding the run list
  rm -rf "$T/rc"; mkdir -p "$T/rc"; chmod 700 "$T/rc"; echo 1000 > "$T/rc.clock"; echo 1000 > "$T/rc/stamp"
  printf '{"workflow_runs":%s}\n' "$1" > "$T/rc/runs.json"
}
run1() { printf '[{"id":1,"head_sha":"%s","status":"%s","conclusion":%s}]' "$1" "$2" "$3"; }
RC="PREPUSH_CI_STATUS=$root/scripts/ci-status.sh CI_STATUS_CACHE_DIR=$T/rc CI_STATUS_CLOCK=$T/rc.clock CI_STATUS_REPO=o/r"
rcs() { ( cd "$F" && env CI_STATUS_CACHE_DIR="$T/rc" CI_STATUS_CLOCK="$T/rc.clock" CI_STATUS_REPO=o/r bash "$root/scripts/ci-status.sh" conclusion "$1" 2>/dev/null; echo "rc=$?" ) | tr '\n' ' '; }
git checkout -q master; HH=$(git rev-parse origin/master)
rcache "$(run1 "$HH" completed '"failure"')"; check "contract: real ci-status prints failure AND exits 1" "failure rc=1 " "$(rcs "$HH")"
rcache "$(run1 "$HH" in_progress null)";      check "contract: real ci-status prints pending AND exits 2" "pending rc=2 " "$(rcs "$HH")"
rcache "$(run1 "$HH" completed '"success"')"; check "contract: real ci-status prints success AND exits 0" "success rc=0 " "$(rcs "$HH")"
rcache "$(run1 "$HH" completed '"failure"')"
try ct1 ch_clean $RC;              check "contract: red tip read through the REAL ci-status: push REFUSED" "1 yes" "$(rc ct1) $(has "$T/out.ct1" 'REFUSED')"
rcache "$(run1 "$HH" completed '"success"')"
try ct2 ch_clean $RC;              check "contract control: green tip through the real ci-status: allowed" "0" "$(rc ct2)"
# 2026-12-24: master run 51609334946 concluded `cancelled` (a job hit its 10-min timeout) and normal pushes landed on top of it. A cancelled run with no
# NEWER run on a descendant head is a failure; one a later master push superseded (the concurrency group) is not.
HP=$(git rev-parse "$HH^")
rcache "$(run1 "$HH" completed '"cancelled"')"
try ct3 ch_clean $RC;              check "contract: a timeout-cancelled newest master run (nothing newer supersedes it): push REFUSED" "1 yes" "$(rc ct3) $(has "$T/out.ct3" 'REFUSED')"   # MUT:nocancelred-guard
rcache "$(printf '[{"id":2,"head_sha":"%s","status":"in_progress","conclusion":null},{"id":1,"head_sha":"%s","status":"completed","conclusion":"cancelled"}]' "$HH" "$HP")"
try ct4 ch_clean $RC;              check "contract control: the cancelled run was superseded by the newer run on the tip (concurrency group): allowed" "0 no" "$(rc ct4) $(has "$T/out.ct4" 'REFUSED')"
git checkout -q master

# the REAL mapping rows, replayed on diffs shaped like the commits that broke master (hermetic: a scratch repo holding the real table,
# the real evidence-record.sh and the real guard; the changed paths are the ones those commits touched)
F2="$T/fx/real"; git init -q -b master "$F2" || exit 2
( cd "$F2" || exit 2
  mkdir -p benchmarks scripts/tests prod-new/template/scripts/tests _shared/probes
  cp "$root/benchmarks/prepush-extra-inputs.tsv" "$root/benchmarks/suite-inputs.tsv" "$root/benchmarks/selftest-weights.tsv" benchmarks/
  cp "$root/scripts/evidence-record.sh" "$root/scripts/prepush-guard.sh" scripts/
  cp "$root/scripts/tests/template-vendored-list-selftest.sh" scripts/tests/
  : > prod-new/template/scripts/stamp-template-provenance.sh
  for d in cassandra clickhouse dynamodb oracle sqlserver; do : > "scripts/tests/assembled-unit-$d-selftest.sh"; done; : > scripts/tests/prepush-budget-selftest.sh  # stubs: the guard plans a suite only if its file exists
  cp "$root/scripts/mirror-drift-check.sh" scripts/
  printf 'mirrors=(\n  "prod-new/template/scripts/tests/zz-selftest.sh:_shared/probes/zz-selftest.sh"\n)\n' > install.sh   # the real array's shape, one pair
  echo 'v1' > _shared/probes/zz-selftest.sh; echo 'v1' > prod-new/template/scripts/tests/zz-selftest.sh
  git add -A && git commit -q --no-verify -m base
  git checkout -q -b mirrorone; echo v2 >> _shared/probes/zz-selftest.sh; git add -A; git commit -q --no-verify -m m1
  git checkout -q master; git checkout -q -b mirrorboth; echo v2 >> _shared/probes/zz-selftest.sh; echo v2 >> prod-new/template/scripts/tests/zz-selftest.sh; git add -A; git commit -q --no-verify -m m2
  git checkout -q master; git checkout -q -b newscript; echo '#!/usr/bin/env bash' > prod-new/template/scripts/zz-fitness.sh; git add -A; git commit -q --no-verify -m s
  git checkout -q master; git checkout -q -b reweigh; echo '# x' >> benchmarks/selftest-weights.tsv; git add -A; git commit -q --no-verify -m w
  git checkout -q master; git checkout -q -b asmsql; mkdir -p prod-new/modules/db-sqlserver/scripts/tests; echo '# x' > prod-new/modules/db-sqlserver/scripts/tests/sqlserver-selftest.sh; git add -A; git commit -q --no-verify -m a
  git checkout -q master; git checkout -q -b evalparts; echo '# x' > benchmarks/prepush-eval-weights.tsv; git add -A; git commit -q --no-verify -m e
) || exit 2
plan_of() { ( cd "$F2" && bash scripts/prepush-guard.sh --plan --base master --head "$1" 2>&1 ); }
plan_of newscript > "$T/plan.new"; plan_of reweigh > "$T/plan.rew"
check "replay: a new script under prod-new/template/scripts selects the VENDORED-list selftest and the probe-wiring gate (88bfeea4, 48cba2ca)" "yes yes" "$(has "$T/plan.new" 'template-vendored-list-selftest.sh') $(has "$T/plan.new" 'gate-gates-are-driven-template')"
check "replay: a selftest-weights.tsv change selects the time-budget gate (794fc59f)" "yes" "$(has "$T/plan.rew" 'gate-time-budget')"
plan_of asmsql > "$T/plan.asm"; plan_of evalparts > "$T/plan.evp"
check "replay: the real db-sqlserver selftest changed selects the five assembled-unit-<db> selftests that read it (04535396)" "yes yes yes yes yes" "$(for d in cassandra clickhouse dynamodb oracle sqlserver; do has "$T/plan.asm" "assembled-unit-$d-selftest.sh"; done | tr '\n' ' ' | sed 's/ $//')"
# --list-stale agrees with the push-time decision (p243): a selected suite whose host needs are unmet is `deferred<TAB>suite` (what the PREPUSH_HEAVY=ok branch
# defers to CI), never `stale`; one whose needs are met and has no stamp is `stale`. Same scratch repo, the real suite-stamp.sh and a private stamp dir.
SQ=prod-new/modules/db-sqlserver/scripts/tests/sqlserver-selftest.sh
cp "$root/scripts/suite-stamp.sh" "$F2/scripts/"
ls_of() { ( cd "$F2" && git checkout -q asmsql && printf '%s\t%s\n' "$SQ" "$1" > benchmarks/prepush-host-needs.tsv && SUITE_STAMP_DIR="$T/ls-stamps" bash scripts/prepush-guard.sh --list-stale --base master --head asmsql 2>/dev/null | grep -F "$SQ"; rm -f benchmarks/prepush-host-needs.tsv; git checkout -q master ); }
check "list-stale: a selected suite whose host need is unmet is listed deferred, not stale" "deferred	$SQ" "$(ls_of zz-no-such-tool-for-this-host)"
check "list-stale: the same suite with its need met and no stamp is stale (refreshed as before)" "stale	$SQ" "$(ls_of sh)"
sed 's/if \[\[ "\$strc" == 4 \]\]; then printf .deferred/if [[ "$strc" == 4 ]]; then printf '"'"'stale/' "$root/scripts/prepush-guard.sh" > "$T/pg-lsmut.sh"
cmp -s "$root/scripts/prepush-guard.sh" "$T/pg-lsmut.sh" && { echo "FAIL: list-stale mutation did not change the guard"; FAILED=$((FAILED+1)); }
cp "$F2/scripts/prepush-guard.sh" "$T/pg-real.sh"; cp "$T/pg-lsmut.sh" "$F2/scripts/prepush-guard.sh"
f0=$FAILED
check "list-stale MUTATION deferred printed as stale again (RED)" "stale	$SQ" "$(ls_of zz-no-such-tool-for-this-host)"
[ "$FAILED" -eq "$f0" ] && echo "MUTATION-RED: list-stale-deferred"
cp "$T/pg-real.sh" "$F2/scripts/prepush-guard.sh"

check "replay: the eval weights table changed selects the prepush-budget selftest that counts the eval parts (e8ff9e6e)" "yes" "$(has "$T/plan.evp" 'prepush-budget-selftest.sh')"

# mirror drift (057a06b9): a diff touching only the _shared side of a mirrored pair selects the drift check, and the check FAILS naming both paths
# and the fix; touching both sides with matching content selects it and it PASSES; dropping the mapping from install.sh selects nothing (RED).
plan_of mirrorone > "$T/plan.m1"; plan_of mirrorboth > "$T/plan.m2"
check "replay: only the _shared side of a mirrored pair changed selects the mirror-drift check (057a06b9)" "yes" "$(has "$T/plan.m1" 'job	mirror-drift')"
( cd "$F2" && git checkout -q mirrorone && bash scripts/mirror-drift-check.sh > "$T/md1.out" 2>&1; echo $? > "$T/md1.rc" )
check "mirror-drift-check on that diff FAILS, names both paths and the fix command" "1 yes yes yes yes" "$(cat "$T/md1.rc") $(has "$T/md1.out" '_shared/probes/zz-selftest.sh') $(has "$T/md1.out" 'prod-new/template/scripts/tests/zz-selftest.sh') $(has "$T/md1.out" 'cp ') $(has "$T/md1.out" 'template-digest.sh --write')"
check "replay: both sides changed identically selects the check" "yes" "$(has "$T/plan.m2" 'job	mirror-drift')"
( cd "$F2" && git checkout -q mirrorboth && bash scripts/mirror-drift-check.sh > "$T/md2.out" 2>&1; echo $? > "$T/md2.rc" )
check "mirror-drift-check with both sides matching PASSES" "0" "$(cat "$T/md2.rc")"
( cd "$F2" && git checkout -q master && git checkout -q -b nomap && printf 'mirrors=(\n)\n' > install.sh && git add -A && git commit -q --no-verify -m nomap \
    && git checkout -q -b nomap1 && echo v2 >> _shared/probes/zz-selftest.sh && git add -A && git commit -q --no-verify -m nm1 )
( cd "$F2" && bash scripts/prepush-guard.sh --plan --base nomap --head nomap1 > "$T/plan.m3" 2>&1 )   # MUT:mirror-map -- mapping dropped: the same edit selects nothing
check "mutation: with the mapping dropped from install.sh the same _shared-only edit selects no mirror-drift check (the mapping is what selects it)" "no" "$(has "$T/plan.m3" 'job	mirror-drift')"

# hermeticity (meta): every selftest that RUNS the guard in a fixture must not read live master state. With an ambient stub that says `failure`
# for everything they must still pass (each sets its own green PREPUSH_CI_STATUS). Goes RED if one drops its stub (the `# MUT:hermetic` line).
printf '#!/usr/bin/env bash\necho failure\nexit 1\n' > "$T/ci-allred.sh"; chmod +x "$T/ci-allred.sh"
for hs in suite-stamp-carry suite-stamp prepush-summary prepush-budget; do
  ( cd "$root" && PREPUSH_CI_STATUS="$T/ci-allred.sh" bash "scripts/tests/$hs-selftest.sh" > "$T/hm.$hs" 2>&1 ); hrc=$?
  check "hermetic: $hs-selftest passes while the ambient ci-status says failure for everything" "0" "$hrc"
done

# the install check
cd "$F" || exit 2
hi() { bash scripts/hooks-installed-check.sh >"$T/hi.out" 2>&1; echo $?; }
check "hooks installed (core.hooksPath=.githooks): check ok" "0 yes" "$(hi) $(has "$T/hi.out" 'hooks-installed: ok')"
git config --unset core.hooksPath
check "hooks NOT installed: check FAILS and says make hooks" "1 yes" "$(hi) $(has "$T/hi.out" 'make hooks')"
check "hooks NOT installed under CI: skipped, rc 0" "0 yes" "$(CI=true hi) $(has "$T/hi.out" 'skipped under CI')"
git config core.hooksPath .githooks; chmod -x .githooks/pre-push
check "pre-push present but not executable: check FAILS" "1 yes" "$(hi) $(has "$T/hi.out" 'pre-push')"
chmod +x .githooks/pre-push

# the wiring in the real repo: check-fast runs the install check, `make hooks` sets the path
cd "$root" || exit 2
check "real Makefile: check-fast calls hooks-installed-check.sh before the recorder" "yes" "$(awk '/^check-fast:/ {f=1; next} f && /hooks-installed-check/ {a=1} f && /evidence-record/ {print (a ? "yes" : "no"); exit}' Makefile)"
check "real Makefile: a hooks target sets core.hooksPath" "yes" "$(has Makefile 'git config core.hooksPath .githooks')"
check "real repo: .githooks/pre-push is tracked and executable" "yes" "$([ -x .githooks/pre-push ] && git ls-files --error-unmatch .githooks/pre-push >/dev/null 2>&1 && echo yes || echo no)"

# ---- p232 (2026-12-15): the two registries a suite derives, checked BEFORE the push (both went red on master AFTER landing) -----------------------
# (a) bf2f5166: 56db3cfc added 11 cases to suite-stamp-carry-selftest.sh without raising its row of benchmarks/mutation-baseline.md, `attest` said
#     `STALE-FAIL ... 18->29` on master. The guard now reads the suite's count from its stamp (scripts/suite-stamp.sh count, written by run-suite.sh) and
#     judges it with scripts/mutation-baseline.sh --touched. (b) af205efb/5992250c: an allowlist row of clock-verdict-allow.tsv left stale by a fix.
# A third fixture repo, so the cases above keep their stubs: the REAL run-suite.sh, suite-stamp.sh, mutation-baseline.sh and clock-verdict-check.py.
F3="$T/fx/f3"
git clone -q "$R" "$F3" 2>/dev/null || exit 2
cd "$F3" || exit 2
git config core.hooksPath .githooks
cp "$root/scripts/run-suite.sh" "$root/scripts/suite-stamp.sh" "$root/scripts/mutation-baseline.sh" "$root/scripts/clock-verdict-check.py" scripts/
cp "$root/scripts/prepush-guard.sh" scripts/
printf '#!/usr/bin/env bash\necho "3 ok, 0 failed"\n' > scripts/tests/grow-selftest.sh
printf '#!/usr/bin/env bash\ns=$SECONDS\nif (( SECONDS - s < 5 )); then echo "1 ok, 0 failed"; fi\n' > scripts/tests/clk-selftest.sh
printf 'scripts/tests/grow-selftest.sh\t10\nscripts/tests/clk-selftest.sh\t10\n' >> benchmarks/selftest-weights.tsv
printf 'scripts/tests/grow-selftest.sh\t.\nscripts/tests/clk-selftest.sh\t.\n' >> benchmarks/suite-inputs.tsv
printf 'scripts/tests/clk-selftest.sh\telapsed-cmp\tSECONDS - s < 5\tmechanism: the fixture row\n' > scripts/clock-verdict-allow.tsv
setrows() { # GROW-COUNT: rewrite the baseline rows (and the derived total) with grow-selftest at that count
  { grep -vE 'grow-selftest|clk-selftest|\*\*total\*\*' benchmarks/mutation-baseline.md; echo "| \`grow-selftest.sh\` | $1 |"; echo '| `clk-selftest.sh` | 1 |'; } > "$T/m3.md"
  sum=$(awk -F'|' '/^\| `[^`]+` \| [0-9]+ \|/ {gsub(/ /,"",$3); s+=$3} END {print s+0}' "$T/m3.md")
  { cat "$T/m3.md"; echo "| **total** | **$sum** |"; } > benchmarks/mutation-baseline.md; }
setrows 3
git add -A && git commit -q --no-verify -m base3 || exit 2
git push -q --no-verify origin HEAD:refs/heads/master || exit 2
git fetch -q origin
ch_grow_noraise() { printf '#!/usr/bin/env bash\necho "20 ok, 0 failed"\n' > scripts/tests/grow-selftest.sh; }                 # 17 cases added, row still 3
ch_grow_raised() { ch_grow_noraise; setrows 20; }                                                                                  # control: the row raised in the same push
ch_grow_small() { printf '#!/usr/bin/env bash\necho "5 ok, 0 failed"\n' > scripts/tests/grow-selftest.sh; }                        # 2 cases: within the tolerance
ch_clk_stale() { printf '#!/usr/bin/env bash\necho "1 ok, 0 failed"\n' > scripts/tests/clk-selftest.sh; }                          # the fix removed the clock comparison; the row is now obsolete
ch_clk_dropped() { ch_clk_stale; : > scripts/clock-verdict-allow.tsv; }                                                            # control: the row dropped in the same push
try growno ch_grow_noraise
check "a push adds cases to a suite without raising its row: REFUSED" "1 yes" "$(rc growno) $(has "$T/out.growno" 'FAIL  baseline-rows')"
check "that refusal names the suite and the counts (recorded 3, measured 20)" "yes" "$(has "$T/out.growno" 'grow-selftest.sh  recorded 3, measured 20')"   # MUT:nobaseline
try growok ch_grow_raised
check "control: the same push with the row raised: allowed, the row check ran" "0 yes" "$(rc growok) $(has "$T/out.growok" 'ok    baseline-rows')"
try growsm ch_grow_small
check "control: 2 cases added (within the tolerance): allowed" "0" "$(rc growsm)"
try clkstale ch_clk_stale
check "an allowlist row made stale by the push: REFUSED, names the row" "1 yes yes" "$(rc clkstale) $(has "$T/out.clkstale" 'FAIL  clock-stale') $(has "$T/out.clkstale" 'stale allowlist row scripts/tests/clk-selftest.sh elapsed-cmp')"   # MUT:noclock
try clkdrop ch_clk_dropped
check "control: the row dropped in the same push: allowed" "0 yes" "$(rc clkdrop) $(has "$T/out.clkdrop" 'ok    clock-stale')"
# (c) the baseline's scope: a MODULE suite (prod-new/modules/*) is not in benchmarks/mutation-baseline.md's glob and must not be refused as NEW;
#     a suite inside the glob without a row still is. (master red e1b5107c fix; the guard refused service-java-a/kotlin-a/kotlin-d.)
ch_mod_suite() { mkdir -p prod-new/modules/m1/scripts/tests; printf '#!/usr/bin/env bash\necho "4 ok, 0 failed"\n' > prod-new/modules/m1/scripts/tests/mod-selftest.sh; }
ch_new_suite() { printf '#!/usr/bin/env bash\necho "4 ok, 0 failed"\n' > scripts/tests/fresh-selftest.sh; printf 'scripts/tests/fresh-selftest.sh\t10\n' >> benchmarks/selftest-weights.tsv; printf 'scripts/tests/fresh-selftest.sh\t.\n' >> benchmarks/suite-inputs.tsv; }
try modsuite ch_mod_suite
check "a touched MODULE suite outside the baseline glob: it ran, not refused as NEW" "yes no" "$(has "$T/out.modsuite" 'modules/m1/scripts/tests/mod-selftest.sh (') $(has "$T/out.modsuite" 'mod-selftest.sh (4 cases) -- ran, but has no row')"
try newsuite ch_new_suite
check "a touched suite inside the glob without a row: REFUSED by baseline-rows" "yes" "$(has "$T/out.newsuite" 'fresh-selftest.sh (4 cases) -- ran, but has no row')"   # MUT:noscope
# (d) the portability CHECKER on the shell a push changes (4608a911: a BSD-first `stat -f ... || stat -c` line under scripts/ went through the guard; CI went red twice)
ch_stat_bad() { printf '#!/usr/bin/env bash\nm=$(stat -f %%Lp x 2>/dev/null %s stat -c %%a x)\necho "$m"\n' '||' > scripts/newstat.sh; }   # the operator is an argument: this file must not trip the checker itself
ch_stat_ok() { printf '#!/usr/bin/env bash\nm=$(stat -c %%a x 2>/dev/null || stat -f %%Lp x)\necho "$m"\n' > scripts/newstat.sh; }
try statbad ch_stat_bad
check "a push adds a BSD-first stat chain (STATORDER): REFUSED, names file:line and the rule" "1 yes yes yes" "$(rc statbad) $(has "$T/out.statbad" 'FAIL  portab-files') $(has "$T/out.statbad" 'STATORDER scripts/newstat.sh:2:') $(has "$T/out.statbad" 'bash _shared/probes/bash-portability-selftest.sh --files scripts/newstat.sh')"   # MUT:noportabfiles
try statok ch_stat_ok
check "control: a clean shell change (the GNU-first chain): allowed, the gate ran" "0 yes" "$(rc statok) $(has "$T/out.statok" 'ok    portab-files')"
try noshell ch_clean
check "a push touching no shell file: allowed, the portab-files gate is skipped" "0 no" "$(rc noshell) $(has "$T/out.noshell" 'portab-files')"
try unrel ch_clean
check "an unrelated push (a notes file): allowed, neither new check ran" "0 no no" "$(rc unrel) $(has "$T/out.unrel" 'baseline-rows') $(has "$T/out.unrel" 'clock-stale')"
# ---- gate-hygiene: the default scope (every tracked *.sh) held to the ratchet; explicit paths ignored both ----
# provenance: candidate; ttl: 2027-03-21; pinning: true
ch_gh_new() { mkdir -p _shared/lib; printf '#!/usr/bin/env bash\nset -euo pipefail\necho x | grep -q x\n' > _shared/lib/zz-gh.sh; }   # outside the old explicit paths
ch_gh_ratcheted() { ch_gh_new; printf '_shared/lib/zz-gh.sh\tGREPQ-UNDER-PIPEFAIL\t%s\tfixture\n' "$(printf 'echo x | grep -q x\n' | git hash-object --stdin | cut -c1-12)" > benchmarks/gate-hygiene-ratchet.tsv; }
try ghnew ch_gh_new
check "gate-hygiene: a new grep -q under pipefail outside the old explicit paths (_shared/lib): push BLOCKED by gate-hygiene, command has no paths" "1 yes yes" "$(rc ghnew) $(has "$T/out.ghnew" 'FAIL  gate-hygiene') $(has "$T/out.ghnew" 'reproduce: bash prod-new/template/scripts/gate-hygiene-fitness.sh')"   # MUT:ghexplicit
try ghrat ch_gh_ratcheted
check "gate-hygiene control: the same hit held by a ratchet row: allowed, gate-hygiene and hygiene-grepq both ran and passed" "0 yes yes" "$(rc ghrat) $(has "$T/out.ghrat" 'ok    gate-hygiene') $(has "$T/out.ghrat" 'ok    hygiene-grepq')"
# ---- hygiene-grepq takes the changed files as ARGUMENTS: a name holding `&`, `$(...)` and a quote is data, never part of the command ----
# provenance: candidate; ttl: 2027-03-21; pinning: false
ch_hq_name() { mkdir -p _shared/hq; printf '#!/usr/bin/env bash\nset -euo pipefail\necho x | grep -q x\n' > '_shared/hq/a&b$(touch PWNED)'"'"'q.sh'; }
try hqname ch_hq_name
check "a changed .sh named with & \$(touch PWNED) and a quote: hygiene-grepq runs on that exact file, flags its hit, and PWNED never appears" "1 yes yes no" "$(rc hqname) $(has "$T/out.hqname" 'FAIL  hygiene-grepq') $(has "$T/out.hqname" "a&b\$(touch PWNED)'q.sh:3") $([ -e PWNED ] || [ -e _shared/hq/PWNED ] && echo yes || echo no)"   # MUT:hqsubst
cd "$root" || exit 2

echo "$((CASES-FAILED)) ok, $FAILED failed"
(( FAILED == 0 ))
