#!/usr/bin/env bash
# write-mask-check-selftest.sh -- every verdict of write-mask-check.sh shown on a real git history, plus a mutation:
# with the deleted-file branch skipped, the "protected test deleted" case must turn red.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
probe="$here/write-mask-check.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/write-mask-selftest.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
pass=0 bad=0

repo="$tmp/r"; mkdir -p "$repo" && cd "$repo" || exit 2
git init -q . && git config user.email t@t && git config user.name t
mkdir -p verification/ratified .github/workflows registries src
echo a > verification/ratified/inv.yaml; echo a > .github/workflows/ci.yaml; echo a > registries/x.yaml
echo a > src/core.go; echo a > src/core_test.go; echo a > src/other_test.go
git add . && git commit -qm base && base=$(git rev-parse HEAD)
cat > "$tmp/ctx.yaml" <<'Y'
task: demo
do_not_touch:
  - verification/ratified/**   # the TCB
  - .github/**
  - registries/**
Y
export PROD_CONTEXT_DIR="$tmp"; cp "$tmp/ctx.yaml" "$tmp/resolved-context.yaml"
unset WRITE_MASK_OVERRIDE WRITE_MASK_APPROVER

# step <name> <commit-message> <shell mutation>: apply to a fresh checkout of base, commit, leave HEAD there
step() { git checkout -q -f --detach "$base"; git clean -fdq; eval "$2"; git add -A; git commit -qm "$1" --allow-empty; }
run_case() { # name want_rc want_substring [extra env assignments via `env`] -- args...
  local name=$1 want=$2 sub=$3; shift 3
  local out rc; out="$("$@" 2>&1)"; rc=$?
  if [[ $rc -eq $want && "$out" == *"$sub"* ]]; then pass=$((pass + 1))
  else echo "FAIL [$name]: rc=$rc want=$want, wanted '$sub' in: $out"; bad=$((bad + 1)); fi
}
check() { bash "$probe" --base "$base" --head HEAD; }

step m1 'echo b >> registries/x.yaml'
run_case "protected file modified" 1 "VIOLATION M registries/x.yaml" check
step m2 'echo b >> .github/workflows/ci.yaml; echo b >> src/core.go'
run_case "CI config named, plain source not" 1 "VIOLATION M .github/workflows/ci.yaml" check
out=$(check 2>&1); [[ "$out" != *"src/core.go"* ]] && pass=$((pass + 1)) || { echo "FAIL [plain source file flagged]: $out"; bad=$((bad + 1)); }
step d1 'git rm -q src/core_test.go'
run_case "protected test deleted" 1 "VIOLATION D src/core_test.go: existing test deleted" check
step t1 'echo b >> src/other_test.go'
run_case "existing test modified" 1 "existing test modified" check
step a1 'echo b > src/new_test.go; echo b >> src/core.go'
run_case "new test added is allowed" 0 "write-mask-check: ok" check
step r1 'git mv src/core_test.go src/renamed_test.go'
run_case "rename counts as delete+add" 1 "VIOLATION D src/core_test.go" check
step m1 'echo b >> registries/x.yaml'
run_case "override recorded" 0 "NOTICE override: registries/x.yaml" env WRITE_MASK_OVERRIDE='registries/**' WRITE_MASK_APPROVER=alan bash "$probe" --base "$base" --head HEAD
run_case "override without approver refused" 2 "without WRITE_MASK_APPROVER" env WRITE_MASK_OVERRIDE='registries/**' bash "$probe" --base "$base" --head HEAD
run_case "override matching nothing refused" 2 "matches no violating path" env WRITE_MASK_OVERRIDE='nope/**' WRITE_MASK_APPROVER=alan bash "$probe" --base "$base" --head HEAD
step m3 'echo b >> registries/x.yaml; echo b >> .github/workflows/ci.yaml'
run_case "override waives only its glob" 1 "VIOLATION M .github/workflows/ci.yaml" env WRITE_MASK_OVERRIDE='registries/**' WRITE_MASK_APPROVER=alan bash "$probe" --base "$base" --head HEAD
step e1 ''
run_case "no diff refused" 2 "diff is empty" check
step m1 'echo b >> registries/x.yaml'
run_case "stdin diff" 1 "VIOLATION M registries/x.yaml" bash -c "git diff --name-status '$base' HEAD | bash '$probe' --diff-stdin"
run_case "stdin R row is delete + add" 1 "VIOLATION D src/core_test.go" bash -c "printf 'R100\tsrc/core_test.go\tsrc/z_test.go\n' | bash '$probe' --diff-stdin"
run_case "no mask refused" 2 "no mask" env -u PROD_CONTEXT_DIR bash "$probe" --base "$base" --head HEAD
printf 'do_not_touch:\n  - <CI config paths>\n' > "$tmp/resolved-context.yaml"
run_case "unfilled slot refused" 2 "unfilled slot" check
cp "$tmp/ctx.yaml" "$tmp/resolved-context.yaml"
run_case "bad ref refused" 2 "git diff failed" bash "$probe" --base nosuchref --head HEAD

# MUTATION: skip the deleted-file branch (D never counts as a change to an existing test); the delete case must go red.
mut="$tmp/mut.sh"; sed "s/elif st in 'MDT' and/elif st in 'MT' and/" "$probe" > "$mut"
if cmp -s "$probe" "$mut"; then echo "FAIL [mutation did not apply]"; bad=$((bad + 1)); else
  step d1 'git rm -q src/core_test.go'
  out="$(bash "$mut" --base "$base" --head HEAD 2>&1)"; rc=$?
  if [[ $rc -eq 0 ]]; then pass=$((pass + 1)); else echo "FAIL [mutation not detected as a miss]: rc=$rc $out"; bad=$((bad + 1)); fi
  # and the real probe still catches it, so the case above is not vacuous
  run_case "mutant is caught by the real case" 1 "existing test deleted" check
fi

echo "write-mask-check-selftest: $pass passed, $bad failed"
[[ $bad -eq 0 ]]
