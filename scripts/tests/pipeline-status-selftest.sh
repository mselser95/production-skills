#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154,SC2319  # the eval-driven cases set variables the cut-out snippets read; `[ ]; echo $?` is a deliberate status capture
# pipeline-status-selftest.sh -- a producer that aborts inside a pipeline must fail the script, not shrink its input. Covers
# _shared/probes/prove-mutation.sh (git apply --numstat | awk), scripts/template-workflow-pins.sh (find | sort),
# scripts/actionlint-pin-check.sh (find | sort -u), scripts/prepull-pinned-images.sh (loop | sort -u), the six sites of the second pass, and the four of the third (find, sed-in-loop, grep rc 2, git status/ls-files/diff in tree_id) (suite-stamp, mirror-drift-check, prepush-summary, single-suite-run-core, skills-static, ci-mutation-shard). A shim `sort` or `awk` on
# PATH prints at most its first input line and exits 134 (the uutils abort of notes/patch-unchecked-pipelines-2026-12-08.md). For each
# script: a clean run carries no abort message, the abort run exits non-zero WITH the message, and a MUTANT copy with the status
# check turned into `|| true` / removed must NOT be caught (so each case is proven able to go RED).
# provenance: candidate; ttl: 2027-06-30; pinning: false
# Final line: "<N> ok, <M> failed". Exit: 0 ok - 1 a case failed.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/pipestatus-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
check() { if [ "$2" = 0 ]; then pass "$1"; else fail "$1" "${3:-}"; fi; }

mkdir -p "$tmp/bin" "$tmp/mut"
for t in sort awk; do
  cat >"$tmp/bin/$t" <<'SHIM'
#!/bin/sh
IFS= read -r l && printf '%s\n' "$l"
cat >/dev/null
exit 134
SHIM
  chmod +x "$tmp/bin/$t"
done

# caught OUTPUT RC MESSAGE: 0 when the run failed AND said MESSAGE
absent() { ! printf '%s' "$1" | grep -qF -- "$2"; }
notcaught() { ! caught "$@"; }
caught() { [ "$2" != 0 ] && printf '%s' "$1" | grep -qF -- "$3"; }

# --- actionlint-pin-check.sh
al="$tmp/al"; mkdir -p "$al/prod-new/template/scripts" "$al/.github/workflows"
printf 'PIN=1.7.7\n' >"$al/prod-new/template/scripts/actionlint-fitness.sh"
printf 'x: go install actionlint@v1.7.7\n' >"$al/.github/workflows/a.yml"
printf 'x: go install actionlint@v1.7.7\n' >"$al/.github/workflows/b.yml"
M='actionlint-pin-check: FAIL: sort aborted'
out=$(bash "$here/scripts/actionlint-pin-check.sh" "$al" 2>&1); rc=$?
check "actionlint-pin-check: clean run passes" "$([ "$rc" = 0 ] && absent "$out" "$M"; echo $?)" "rc=$rc"
out=$(PATH="$tmp/bin:$PATH" bash "$here/scripts/actionlint-pin-check.sh" "$al" 2>&1); rc=$?
caught "$out" "$rc" "$M"; check "actionlint-pin-check: aborted sort fails loudly" $? "rc=$rc"
sed 's/ || { echo "actionlint-pin-check: FAIL: sort aborted.*$/ || true/' "$here/scripts/actionlint-pin-check.sh" >"$tmp/mut/al.sh"
out=$(PATH="$tmp/bin:$PATH" bash "$tmp/mut/al.sh" "$al" 2>&1); rc=$?
notcaught "$out" "$rc" "$M"; check "actionlint-pin-check: mutant without the check is NOT caught (case can go RED)" $? "rc=$rc"

# --- template-workflow-pins.sh
tw="$tmp/tw"; mkdir -p "$tw/.github/workflows" "$tw/.github/actions/a"
printf 'name: x\non: push\njobs: {}\n' >"$tw/.github/workflows/w.yml"
printf 'name: a\nruns:\n  using: composite\n  steps: []\n' >"$tw/.github/actions/a/action.yml"
M='template-workflow-pins: sort aborted'
out=$(bash "$here/scripts/template-workflow-pins.sh" "$tw/.github/workflows" 2>&1); rc=$?
check "template-workflow-pins: clean run carries no abort message" "$(absent "$out" "$M"; echo $?)" "rc=$rc"
out=$(PATH="$tmp/bin:$PATH" bash "$here/scripts/template-workflow-pins.sh" "$tw/.github/workflows" 2>&1); rc=$?
caught "$out" "$rc" "$M"; check "template-workflow-pins: aborted sort fails loudly" $? "rc=$rc"
sed 's/ || { echo "template-workflow-pins: sort aborted.*$/ || true/' "$here/scripts/template-workflow-pins.sh" >"$tmp/mut/tw.sh"
out=$(PATH="$tmp/bin:$PATH" bash "$tmp/mut/tw.sh" "$tw/.github/workflows" 2>&1); rc=$?
notcaught "$out" "$rc" "$M"; check "template-workflow-pins: mutant without the check is NOT caught (case can go RED)" $? "rc=$rc"

# --- prepull-pinned-images.sh
pp="$tmp/pp"; mkdir -p "$pp/prod-new/modules/db/postgres/observability"
D1=sha256:1111111111111111111111111111111111111111111111111111111111111111
printf 'prometheus.image = quay.io/prometheus/prometheus\nprometheus.tag = v3.0.0\nprometheus.digest = %s\n' "$D1" \
  >"$pp/prod-new/modules/db/postgres/observability/image.lock"
mkdir -p "$tmp/bin2"
# shellcheck disable=SC2016
printf '#!/bin/sh\nfor a; do l=$a; done\necho "$l"\nexit 0\n' >"$tmp/bin2/docker"; chmod +x "$tmp/bin2/docker"
M='module-rules: sort aborted'
out=$(PATH="$tmp/bin2:$PATH" PREPULL_ROOT="$pp" bash "$here/scripts/prepull-pinned-images.sh" 2>&1); rc=$?
check "prepull-pinned-images: clean run passes" "$([ "$rc" = 0 ] && absent "$out" "$M"; echo $?)" "rc=$rc"
cat >"$tmp/bin2/sort" <<'SHIM'
#!/bin/sh
cat
exit 134
SHIM
chmod +x "$tmp/bin2/sort"
out=$(PATH="$tmp/bin2:$PATH" PREPULL_ROOT="$pp" bash "$here/scripts/prepull-pinned-images.sh" 2>&1); rc=$?
caught "$out" "$rc" "$M"; check "prepull-pinned-images: aborted sort (full output, rc 134) fails loudly" $? "rc=$rc"
# shellcheck disable=SC2016
sed 's/; st=("${PIPESTATUS\[@\]}"); exit \$((st\[0\] || st\[1\]))) || { echo "module-rules: sort aborted.*$/)/' "$here/scripts/prepull-pinned-images.sh" >"$tmp/mut/pp.sh"
out=$(PATH="$tmp/bin2:$PATH" PREPULL_ROOT="$pp" bash "$tmp/mut/pp.sh" 2>&1); rc=$?
notcaught "$out" "$rc" "$M"; check "prepull-pinned-images: mutant without the check is NOT caught (case can go RED)" $? "rc=$rc"

# --- prove-mutation.sh (needs a git repo: the patch applies from its root)
pm="$tmp/pm"; mkdir -p "$pm"
(cd "$pm" && git init -q . && printf 'a\n' >f.txt && git add f.txt && git -c user.name=t -c user.email=t@t commit -qm i \
  && printf 'b\n' >f.txt && git diff >"$tmp/p.patch" && git checkout -q f.txt)
M='numstat parse aborted'
out=$(cd "$pm" && PATH="$tmp/bin:$PATH" bash "$here/_shared/probes/prove-mutation.sh" --no-baseline "$tmp/p.patch" -- true 2>&1); rc=$?
caught "$out" "$rc" "$M"; check "prove-mutation: aborted awk fails loudly" $? "rc=$rc"
out=$(cd "$pm" && bash "$here/_shared/probes/prove-mutation.sh" --no-baseline "$tmp/p.patch" -- true 2>&1); rc=$?
check "prove-mutation: clean run carries no abort message" "$(absent "$out" "$M"; echo $?)" "rc=$rc"
sed 's/ || { echo "ERROR numstat parse aborted.*$/ || true/' "$here/_shared/probes/prove-mutation.sh" >"$tmp/mut/pm.sh"
out=$(cd "$pm" && PATH="$tmp/bin:$PATH" bash "$tmp/mut/pm.sh" --no-baseline "$tmp/p.patch" -- true 2>&1); rc=$?
notcaught "$out" "$rc" "$M"; check "prove-mutation: mutant without the check is NOT caught (case can go RED)" $? "rc=$rc"

# --- the six sites added after the first four: suite-stamp.sh (manifest + carry_ok), mirror-drift-check.sh, prepush-summary.sh,
# single-suite-run-core.sh (go list), skills-static.sh (find | sort) and ci-mutation-shard.sh (awk | sort > file). Each: a clean run
# carries no abort message, the abort run fails loudly WITH it, and a mutant with the check cut out is NOT caught.
mutate() { sed "$1" "$2" >"$3"; }   # mutate SEDEXPR SRC DST; a mutant that equals its source would prove nothing
mutated() { ! cmp -s "$1" "$2"; }

# suite-stamp.sh digest: git ls-files | sort -z | tr | while
ss="$tmp/ss"; mkdir -p "$ss/scripts"   # the script works on the repo it lives in: a scratch repo holding a copy
cp "$here/scripts/suite-stamp.sh" "$ss/scripts/"
(cd "$ss" && git init -q . && printf 'x\n' >suite.sh && git add suite.sh scripts && git -c user.name=t -c user.email=t@t commit -qm i)
M='manifest: the input listing aborted'
out=$(cd "$ss" && bash "$ss/scripts/suite-stamp.sh" digest suite.sh 2>&1); rc=$?
check "suite-stamp digest: clean run passes" "$([ "$rc" = 0 ] && absent "$out" "$M"; echo $?)" "rc=$rc"
out=$(cd "$ss" && PATH="$tmp/bin:$PATH" bash "$ss/scripts/suite-stamp.sh" digest suite.sh 2>&1); rc=$?
caught "$out" "$rc" "$M"; check "suite-stamp digest: aborted sort fails loudly" $? "rc=$rc"
mutate 's/) || die "manifest: the input listing aborted.*$/)/' "$ss/scripts/suite-stamp.sh" "$ss/scripts/mut.sh"
mutated "$ss/scripts/mut.sh" "$ss/scripts/suite-stamp.sh" || fail "suite-stamp digest: the mutation did not apply"
out=$(cd "$ss" && PATH="$tmp/bin:$PATH" bash "$ss/scripts/mut.sh" digest suite.sh 2>&1); rc=$?
notcaught "$out" "$rc" "$M"; check "suite-stamp digest: mutant without the check is NOT caught (case can go RED)" $? "rc=$rc"
rm -f "$ss/scripts/mut.sh"   # an untracked file under the digest's inputs would make the carry_ok cases below refuse

# suite-stamp.sh carry_ok: { git diff; git ls-files } | sort -u (the function is cut out of the script and driven alone)
carry() { # SCRIPT [PATH-PREFIX]: carry_ok on a clean tree whose stamp commit is HEAD and whose upstream is HEAD; prints the rc
  ( cd "$ss" && eval "specs_of() { echo .; }; $(sed -n '/^carry_ok()/,/^}/p' "$1")" \
    && SUITE_STAMP_UPSTREAM=HEAD PATH="${2:-}$PATH" carry_ok suite.sh "$(git rev-parse HEAD)" 2>&1; echo "rc=$?" ); }
M='carry_ok: sort aborted'
out=$(carry "$here/scripts/suite-stamp.sh")
check "suite-stamp carry_ok: clean run carries the stamp" "$(absent "$out" "$M" && printf '%s' "$out" | grep -qx 'rc=0'; echo $?)" "$out"
out=$(carry "$here/scripts/suite-stamp.sh" "$tmp/bin:")
caught "$out" 1 "$M" && printf '%s' "$out" | grep -qx 'rc=1'; check "suite-stamp carry_ok: aborted sort refuses the carry loudly" $? "$out"
mutate 's/ || { echo "suite-stamp: carry_ok: sort aborted.*$/ || true/' "$here/scripts/suite-stamp.sh" "$tmp/mut/cs.sh"
mutated "$tmp/mut/cs.sh" "$here/scripts/suite-stamp.sh" || fail "suite-stamp carry_ok: the mutation did not apply"
out=$(carry "$tmp/mut/cs.sh" "$tmp/bin:")
notcaught "$out" 1 "$M"; check "suite-stamp carry_ok: mutant without the check is NOT caught (case can go RED)" $? "$out"

# mirror-drift-check.sh: sed | grep | grep | tr | awk (awk aborts after one line; the pair list would shrink to one)
md="$tmp/md"; mkdir -p "$md/scripts"; cp "$here/scripts/mirror-drift-check.sh" "$md/scripts/"
printf 'mirrors=(\n  "a.sh:b.sh"\n  "c.sh:d.sh"\n)\n' >"$md/install.sh"
M='tr|awk aborted deriving the pairs'
out=$(bash "$md/scripts/mirror-drift-check.sh" --pairs 2>&1); rc=$?
check "mirror-drift-check: clean run lists both pairs" "$([ "$rc" = 0 ] && [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 2 ]; echo $?)" "rc=$rc"
out=$(PATH="$tmp/bin:$PATH" bash "$md/scripts/mirror-drift-check.sh" --pairs 2>&1); rc=$?
caught "$out" "$rc" "$M"; check "mirror-drift-check: aborted awk fails loudly" $? "rc=$rc"
mutate 's/ || { echo "mirror-drift-check: tr|awk aborted.*$/ || true/' "$md/scripts/mirror-drift-check.sh" "$tmp/mut/md.sh"
mutated "$tmp/mut/md.sh" "$md/scripts/mirror-drift-check.sh" || fail "mirror-drift-check: the mutation did not apply"
mkdir -p "$tmp/mut/mdroot/scripts"; cp "$tmp/mut/md.sh" "$tmp/mut/mdroot/scripts/mirror-drift-check.sh"; cp "$md/install.sh" "$tmp/mut/mdroot/"
out=$(PATH="$tmp/bin:$PATH" bash "$tmp/mut/mdroot/scripts/mirror-drift-check.sh" --pairs 2>&1); rc=$?
notcaught "$out" "$rc" "$M"; check "mirror-drift-check: mutant without the check is NOT caught (case can go RED)" $? "rc=$rc"

# prepush-summary.sh lint: grep | grep | sort -u over a suite's includes (the summary line lives in the include)
ps="$tmp/ps"; mkdir -p "$ps/scripts" "$ps/t"; cp "$here/scripts/prepush-summary.sh" "$ps/scripts/"
printf '#!/bin/bash\n. lib.sh\n' >"$ps/t/s.sh"; printf 'echo "$n ok, 0 failed"\n' >"$ps/t/lib.sh"
M='sort aborted listing the includes'
out=$(bash "$ps/scripts/prepush-summary.sh" lint t/s.sh 2>&1); rc=$?
check "prepush-summary: clean run finds the summary in the include" "$([ "$rc" = 0 ] && absent "$out" "$M"; echo $?)" "rc=$rc"
out=$(PATH="$tmp/bin:$PATH" bash "$ps/scripts/prepush-summary.sh" lint t/s.sh 2>&1); rc=$?
caught "$out" "$rc" "$M"; check "prepush-summary: aborted sort fails loudly" $? "rc=$rc"
mkdir -p "$tmp/mut/psroot/scripts"; cp -R "$ps/t" "$tmp/mut/psroot/t"
mutate 's/ || { echo "prepush-summary: sort aborted.*$/ || true/' "$ps/scripts/prepush-summary.sh" "$tmp/mut/psroot/scripts/prepush-summary.sh"
mutated "$tmp/mut/psroot/scripts/prepush-summary.sh" "$ps/scripts/prepush-summary.sh" || fail "prepush-summary: the mutation did not apply"
out=$(PATH="$tmp/bin:$PATH" bash "$tmp/mut/psroot/scripts/prepush-summary.sh" lint t/s.sh 2>&1); rc=$?
notcaught "$out" "$rc" "$M"; check "prepush-summary: mutant without the check is NOT caught (case can go RED)" $? "rc=$rc"

# single-suite-run-core.sh: `go list` failing must be one FAIL, not an empty sample package (the two lines are cut out and driven alone)
mkdir -p "$tmp/gobin" "$tmp/gobad"
printf '#!/bin/sh\nprintf "2 pkg/a\\n1 pkg/b\\n"\n' >"$tmp/gobin/go"; printf '#!/bin/sh\nexit 3\n' >"$tmp/gobad/go"; chmod +x "$tmp/gobin/go" "$tmp/gobad/go"
golist_run() { # SCRIPT GOBIN: prints "failures=N small=X"
  ( repo_root="$tmp"; failures=0; PATH="$2:$PATH"; eval "$(sed -n '/^    golist=/,/^    small=/p' "$1")"; echo "failures=$failures small=${small:-}" ); }
out=$(golist_run "$here/_shared/probes/single-suite-run-core.sh" "$tmp/gobin" 2>&1)
check "single-suite-run-core: clean go list picks the smallest package" "$([ "$out" = "failures=0 small=pkg/b" ]; echo $?)" "$out"
out=$(golist_run "$here/_shared/probes/single-suite-run-core.sh" "$tmp/gobad" 2>&1)
check "single-suite-run-core: failing go list is one FAIL" "$(printf '%s' "$out" | grep -qF 'FAIL R: go list exited 3' && printf '%s' "$out" | grep -qF 'failures=1'; echo $?)" "$out"
mutate '/FAIL R: go list exited/d' "$here/_shared/probes/single-suite-run-core.sh" "$tmp/mut/ss2.sh"
mutated "$tmp/mut/ss2.sh" "$here/_shared/probes/single-suite-run-core.sh" || fail "single-suite-run-core: the mutation did not apply"
out=$(golist_run "$tmp/mut/ss2.sh" "$tmp/gobad" 2>&1)
check "single-suite-run-core: mutant without the check is NOT caught (case can go RED)" "$(printf '%s' "$out" | grep -qF 'failures=0'; echo $?)" "$out"

# skills-static.sh: the references listing (find | sort) feeding the sql-parse check (the two lines are cut out and driven alone)
sk="$tmp/sk"; mkdir -p "$sk/references"; : >"$sk/references/a.md"; : >"$sk/references/b.md"
refs_run() { # SCRIPT [PATH-PREFIX]: prints the fail calls then the number of listed files
  ( dir="$sk"; s=demo; fails=0; fail() { echo "FAIL $1 $2"; }; PATH="${2:-}$PATH"
    eval "$(sed -n '/^    reflist=/{p;n;p;}' "$1")"; printf 'listed=%s\n' "$(printf '%s' "$reflist" | grep -c .)" ); }
M='references/ listing aborted'
out=$(refs_run "$here/_shared/probes/skills-static.sh")
check "skills-static: clean run lists both references" "$(absent "$out" "$M" && printf '%s' "$out" | grep -qx 'listed=2'; echo $?)" "$out"
out=$(refs_run "$here/_shared/probes/skills-static.sh" "$tmp/bin:")
check "skills-static: aborted sort is a FAIL and the list is not trusted" "$(printf '%s' "$out" | grep -qF "$M" && printf '%s' "$out" | grep -qx 'listed=0'; echo $?)" "$out"
mutate 's/^      || { fail "$s" "references\/ listing aborted.*$/      || true/' "$here/_shared/probes/skills-static.sh" "$tmp/mut/sk.sh"
mutated "$tmp/mut/sk.sh" "$here/_shared/probes/skills-static.sh" || fail "skills-static: the mutation did not apply"
out=$(refs_run "$tmp/mut/sk.sh" "$tmp/bin:")
notcaught "$out" 1 "$M"; check "skills-static: mutant without the check is NOT caught (case can go RED)" $? "$out"

# ci-mutation-shard.sh: awk | sort > file (the awk dying must reach `bad`, not leave a short expected list)
printf '0\tm1\trun\n1\tm2\tskip\n' >"$tmp/man.tsv"; mkdir -p "$tmp/scr"
shard_run() { # SCRIPT MARKER [PATH-PREFIX]: runs the one line that carries MARKER; prints bad=
  ( man="$tmp/man.tsv"; scratch="$tmp/scr"; suite=s; si=0; sn=2; bad=""; PATH="${3:-}$PATH"
    eval "$(grep -F -- "$2" "$1" | head -n 1)"; echo "bad=$bad" ); }
printf '1 m2\n' >"$tmp/scr/s.res"
for site in 'expected-slice-listing-aborted:.expect"' 'slice-check-aborted:.slice"' 'reported-ids-listing-aborted:.got"'; do
  mk=${site%%:*}; loc=${site#*:}
  out=$(shard_run "$here/scripts/ci-mutation-shard.sh" "$mk")
  check "ci-mutation-shard $mk: clean run leaves bad empty" "$([ "$out" = "bad=" ]; echo $?)" "$out"
  out=$(shard_run "$here/scripts/ci-mutation-shard.sh" "$mk" "$tmp/bin:")
  check "ci-mutation-shard $mk: aborted awk reaches bad" "$(printf '%s' "$out" | grep -qF "$mk"; echo $?)" "$out"
  mutate "s/ || bad=\"\$bad $mk\"//" "$here/scripts/ci-mutation-shard.sh" "$tmp/mut/cm.sh"
  mutated "$tmp/mut/cm.sh" "$here/scripts/ci-mutation-shard.sh" || fail "ci-mutation-shard $mk: the mutation did not apply"
  out=$(shard_run "$tmp/mut/cm.sh" "$loc" "$tmp/bin:")
  check "ci-mutation-shard $mk: mutant without the check is NOT caught (case can go RED)" "$(printf '%s' "$out" | grep -qx 'bad='; echo $?)" "$out"
done

# --- the four sites of the third pass: a producer that FAILS (prints, then exits non-zero) must fail the script
# (1) actionlint-pin-check.sh: find (was `|| true`)
mkdir -p "$tmp/binf"
printf '#!/bin/sh\n/usr/bin/find "$@"\nexit 1\n' >"$tmp/binf/find"; chmod +x "$tmp/binf/find"
M='actionlint-pin-check: FAIL: find aborted'
out=$(bash "$here/scripts/actionlint-pin-check.sh" "$al" 2>&1); rc=$?
check "actionlint-pin-check find: clean run passes without the message" "$([ "$rc" = 0 ] && absent "$out" "$M"; echo $?)" "rc=$rc"
out=$(PATH="$tmp/binf:$PATH" bash "$here/scripts/actionlint-pin-check.sh" "$al" 2>&1); rc=$?
caught "$out" "$rc" "$M"; check "actionlint-pin-check find: a find that lists and then exits 1 fails loudly" $? "rc=$rc"
mutate 's/    || { echo "actionlint-pin-check: FAIL: find aborted.*$/    || true/' "$here/scripts/actionlint-pin-check.sh" "$tmp/mut/alf.sh"
mutated "$tmp/mut/alf.sh" "$here/scripts/actionlint-pin-check.sh" || fail "actionlint-pin-check find: the mutation did not apply"
out=$(PATH="$tmp/binf:$PATH" bash "$tmp/mut/alf.sh" "$al" 2>&1); rc=$?
notcaught "$out" "$rc" "$M"; check "actionlint-pin-check find: mutant without the check is NOT caught (case can go RED)" $? "rc=$rc"

# (2) prepull-pinned-images.sh: the sed calls inside the producer loop (was only PIPESTATUS[1], the sort)
mkdir -p "$tmp/bins"
printf '#!/bin/sh\n/usr/bin/sed "$@"\nexit 1\n' >"$tmp/bins/sed"; chmod +x "$tmp/bins/sed"
M='module-rules: sort aborted'
out=$(PATH="$tmp/bins:$tmp/bin2:$PATH" PREPULL_ROOT="$pp" bash "$here/scripts/prepull-pinned-images.sh" 2>&1); rc=$?
caught "$out" "$rc" "$M"; check "prepull-pinned-images sed: a failing sed in the producer loop fails loudly" $? "rc=$rc"
rm -f "$tmp/bin2/sort"
out=$(PATH="$tmp/bin2:$PATH" PREPULL_ROOT="$pp" bash "$here/scripts/prepull-pinned-images.sh" 2>&1); rc=$?
check "prepull-pinned-images sed: clean run (no sort shim) passes" "$([ "$rc" = 0 ] && absent "$out" "$M"; echo $?)" "rc=$rc"
mutate 's/; st=("${PIPESTATUS\[@\]}"); exit \$((st\[0\] || st\[1\])))/; exit "${PIPESTATUS[1]}")/; s/ || exit 1; tag=/; tag=/; s/ || exit 1; digest=/; digest=/; s/ || exit 1$//' "$here/scripts/prepull-pinned-images.sh" "$tmp/mut/ppsed.sh"
mutated "$tmp/mut/ppsed.sh" "$here/scripts/prepull-pinned-images.sh" || fail "prepull-pinned-images sed: the mutation did not apply"
out=$(PATH="$tmp/bins:$tmp/bin2:$PATH" PREPULL_ROOT="$pp" bash "$tmp/mut/ppsed.sh" 2>&1); rc=$?
notcaught "$out" "$rc" "$M"; check "prepull-pinned-images sed: mutant without the checks is NOT caught (case can go RED)" $? "rc=$rc"

# (3) gap-report-consistency.sh: a grep exiting 2 was read as "agrees"; exit 1 (no match) stays an empty result
gp="$tmp/gp"; mkdir -p "$gp/scripts" "$gp/.prod" "$tmp/bing"
cp "$here/scripts/gap-report-consistency.sh" "$gp/scripts/"
printf '| id | what | sev |\n|---|---|---|\n| a | x | \xe2\x80\x94 |\n| b | y | high |\n\n- **high (1).**\n' >"$gp/.prod/gap-report.md"
# shellcheck disable=SC2016
printf '#!/bin/sh\ncase "$*" in *"[0-9]+"*) exit 2;; esac\nexec /usr/bin/grep "$@"\n' >"$tmp/bing/grep"; chmod +x "$tmp/bing/grep"
M='gap-report-consistency: grep aborted'
out=$(bash "$gp/scripts/gap-report-consistency.sh" 2>&1); rc=$?
check "gap-report-consistency: clean run agrees (grep exit 1 on absent severities is an empty result)" "$([ "$rc" = 0 ] && absent "$out" "$M"; echo $?)" "rc=$rc $out"
out=$(PATH="$tmp/bing:$PATH" bash "$gp/scripts/gap-report-consistency.sh" 2>&1); rc=$?
caught "$out" "$rc" "$M"; check "gap-report-consistency: a grep exiting 2 fails loudly" $? "rc=$rc"
mutate 's/if (( rc > 1 ))/if (( rc > 99 ))/' "$here/scripts/gap-report-consistency.sh" "$gp/scripts/mut.sh"
mutated "$gp/scripts/mut.sh" "$here/scripts/gap-report-consistency.sh" || fail "gap-report-consistency: the mutation did not apply"
out=$(PATH="$tmp/bing:$PATH" bash "$gp/scripts/mut.sh" 2>&1); rc=$?
notcaught "$out" "$rc" "$M"; check "gap-report-consistency: mutant without the check is NOT caught (case can go RED)" $? "rc=$rc"

# (4) run-once.sh tree_id: git status / ls-files / diff / hash-object failing must not give a wrong tree identity.
# The script re-execs under `env -i`, so the git shim reads its failure switch from a FILE, not the environment.
ro="$tmp/ro"; mkdir -p "$ro/scripts" "$tmp/bingit"
cp "$here/scripts/run-once.sh" "$ro/scripts/"
(cd "$ro" && git init -q . && printf 'a\n' >a && git add a && GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git commit -qm i \
  && printf 'b\n' >a && printf 'u\n' >untracked.txt)
realgit=$(command -v git)
cat >"$tmp/bingit/git" <<SHIM
#!/bin/sh
sw=\$(cat "$tmp/git.switch" 2>/dev/null)
[ "\$sw" = "\$1" ] && exit 1
exec "$realgit" "\$@"
SHIM
chmod +x "$tmp/bingit/git"
: >"$tmp/git.switch"
M='run-once: '
out=$(cd "$ro" && PATH="$tmp/bingit:$PATH" bash scripts/run-once.sh tree-id 2>&1); rc=$?
check "run-once tree_id: clean run gives a dirty-<hash> identity" "$([ "$rc" = 0 ] && printf '%s' "$out" | grep -qE '^[0-9a-f]{40}\+dirty-[0-9a-f]{64}$'; echo $?)" "rc=$rc $out"
for sw in status ls-files diff hash-object; do
  printf '%s' "$sw" >"$tmp/git.switch"
  out=$(cd "$ro" && PATH="$tmp/bingit:$PATH" bash scripts/run-once.sh tree-id 2>&1); rc=$?
  caught "$out" "$rc" "$M"; check "run-once tree_id: git $sw failing is no tree identity (rc!=0, no hash printed)" "$([ $? = 0 ] && ! printf '%s' "$out" | grep -qE '\+(dirty|clean)'; echo $?)" "rc=$rc $out"
done
for site in 'status:git status failed' 'ls-files:git ls-files failed'; do
  sw=${site%%:*}; mk=${site#*:}
  mutate "s/ || { echo \"run-once: $mk.*\$//" "$here/scripts/run-once.sh" "$ro/scripts/mut.sh"
  mutated "$ro/scripts/mut.sh" "$here/scripts/run-once.sh" || fail "run-once tree_id $sw: the mutation did not apply"
  printf '%s' "$sw" >"$tmp/git.switch"
  out=$(cd "$ro" && PATH="$tmp/bingit:$PATH" bash scripts/mut.sh tree-id 2>&1); rc=$?
  notcaught "$out" "$rc" "$M"; check "run-once tree_id $sw: mutant without the check is NOT caught (case can go RED)" $? "rc=$rc $out"
done
mutate 's/ || exit 1$//; s/ || exit 1; fi$/; fi/; s/; ps=("${PIPESTATUS\[@\]}"); exit \$((ps\[0\] || ps\[1\]))) || { echo "run-once: git diff.*$/)/' "$here/scripts/run-once.sh" "$ro/scripts/mut.sh"
mutated "$ro/scripts/mut.sh" "$here/scripts/run-once.sh" || fail "run-once tree_id diff: the mutation did not apply"
printf 'hash-object' >"$tmp/git.switch"
out=$(cd "$ro" && PATH="$tmp/bingit:$PATH" bash scripts/mut.sh tree-id 2>&1); rc=$?
notcaught "$out" "$rc" "$M"; check "run-once tree_id diff/hash-object: mutant without the checks is NOT caught (case can go RED)" $? "rc=$rc $out"

echo "$ok ok, $bad failed"
[ "$bad" = 0 ]
