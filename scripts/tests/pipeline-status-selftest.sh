#!/usr/bin/env bash
# pipeline-status-selftest.sh -- a producer that aborts inside a pipeline must fail the script, not shrink its input. Covers
# _shared/probes/prove-mutation.sh (git apply --numstat | awk), scripts/template-workflow-pins.sh (find | sort),
# scripts/actionlint-pin-check.sh (find | sort -u) and scripts/prepull-pinned-images.sh (loop | sort -u). A shim `sort` or `awk` on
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
sed 's/; exit "${PIPESTATUS\[1\]}") || { echo "module-rules: sort aborted.*$/)/' "$here/scripts/prepull-pinned-images.sh" >"$tmp/mut/pp.sh"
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

echo "$ok ok, $bad failed"
[ "$bad" = 0 ]
