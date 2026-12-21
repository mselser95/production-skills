#!/usr/bin/env bash
# write-mask-check-selftest.sh -- every verdict of write-mask-check.sh shown on a real git history, plus a mutation:
# with the deleted-file branch skipped, the "protected test deleted" case must turn red.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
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
run_case "protected file modified" 1 "VIOLATION M 'registries/x.yaml'" check
step m2 'echo b >> .github/workflows/ci.yaml; echo b >> src/core.go'
run_case "CI config named, plain source not" 1 "VIOLATION M '.github/workflows/ci.yaml'" check
out=$(check 2>&1); [[ "$out" != *"src/core.go"* ]] && pass=$((pass + 1)) || { echo "FAIL [plain source file flagged]: $out"; bad=$((bad + 1)); }
step d1 'git rm -q src/core_test.go'
run_case "protected test deleted" 1 "VIOLATION D 'src/core_test.go': existing test deleted" check
step t1 'echo b >> src/other_test.go'
run_case "existing test modified" 1 "existing test modified" check
step a1 'echo b > src/new_test.go; echo b >> src/core.go'
run_case "new test added is allowed" 0 "write-mask-check: ok" check
step r1 'git mv src/core_test.go src/renamed_test.go'
run_case "rename counts as delete+add" 1 "VIOLATION D 'src/core_test.go'" check
step m1 'echo b >> registries/x.yaml'
run_case "override recorded" 0 "NOTICE override: 'registries/x.yaml'" env WRITE_MASK_OVERRIDE='registries/**' WRITE_MASK_APPROVER=alan bash "$probe" --base "$base" --head HEAD
run_case "override without approver refused" 2 "without WRITE_MASK_APPROVER" env WRITE_MASK_OVERRIDE='registries/**' bash "$probe" --base "$base" --head HEAD
run_case "override matching nothing refused" 2 "matches no violating path" env WRITE_MASK_OVERRIDE='nope/**' WRITE_MASK_APPROVER=alan bash "$probe" --base "$base" --head HEAD
step m3 'echo b >> registries/x.yaml; echo b >> .github/workflows/ci.yaml'
run_case "override waives only its glob" 1 "VIOLATION M '.github/workflows/ci.yaml'" env WRITE_MASK_OVERRIDE='registries/**' WRITE_MASK_APPROVER=alan bash "$probe" --base "$base" --head HEAD
step e1 ''
run_case "no diff refused" 2 "diff is empty" check
step m1 'echo b >> registries/x.yaml'
run_case "stdin diff (-z)" 1 "VIOLATION M 'registries/x.yaml'" bash -c "git diff --name-status --no-renames -z '$base' HEAD | bash '$probe' --diff-stdin --base '$base'"
run_case "stdin R row is delete + add" 1 "VIOLATION D 'src/core_test.go'" bash -c "printf 'R100\0src/core_test.go\0src/z_test.go\0' | bash '$probe' --diff-stdin --base '$base'"
run_case "stdin without NUL refused" 2 "not NUL-separated" bash -c "git diff --name-status '$base' HEAD | bash '$probe' --diff-stdin --base '$base'"
run_case "stdin truncated refused" 2 "refused" bash -c "printf 'R100\0src/core_test.go\0' | bash '$probe' --diff-stdin --base '$base'"
run_case "stdin garbage status refused" 2 "unreadable status" bash -c "printf 'ZZ\0a\0' | bash '$probe' --diff-stdin --base '$base'"
run_case "no mask refused" 2 "no mask" env -u PROD_CONTEXT_DIR bash "$probe" --base "$base" --head HEAD
printf 'do_not_touch:\n  - <CI config paths>\n' > "$tmp/resolved-context.yaml"
run_case "unfilled slot refused" 2 "unfilled slot" check
cp "$tmp/ctx.yaml" "$tmp/resolved-context.yaml"
run_case "bad ref refused" 2 "git diff failed" bash "$probe" --base nosuchref --head HEAD


# --- mask entry validation (a typo or prose protects nothing, so it is refused, not ignored)
ctxrun() { printf '%s\n' "$1" > "$tmp/resolved-context.yaml"; shift; run_case "$@"; }
step m1 'echo b >> registries/x.yaml'
ctxrun $'do_not_touch:\n  - registries/**\n  - the CI config (whatever it is)' "prose entry refused" 2 "not a path glob" check
ctxrun $'do_not_touch:\n  - regsitries/**' "entry matching nothing at base refused" 2 "matches no path in the base tree" check
ctxrun $'do_not_touch:\n  - registries/x.yaml\n' "bare entry protects the path" 1 "VIOLATION M 'registries/x.yaml'" check
ctxrun $'do_not_touch:\n  - registries\n' "bare dir entry protects its subtree" 1 "VIOLATION M 'registries/x.yaml'" check
ctxrun $'do_not_touch:\n  - registries/**\n  - later/file.yaml!new\n' "!new declares a path that does not exist yet" 1 "VIOLATION M 'registries/x.yaml'" check
ctxrun $'do_not_touch:\n  - ../escape\n' "dotdot entry refused" 2 "not a path glob" check
cp "$tmp/ctx.yaml" "$tmp/resolved-context.yaml"

# --- hostile path names: tab, quote, newline, non-ASCII, in git mode and in stdin mode
step h1 'mkdir -p registries; p=$(printf "registries/a\tb\"c\n\303\251.yaml"); echo x > "$p"'
run_case "hostile path caught (git mode)" 1 "VIOLATION A" check
run_case "hostile path caught (stdin mode)" 1 "VIOLATION A" bash -c "git diff --name-status --no-renames -z '$base' HEAD | bash '$probe' --diff-stdin --base '$base'"

# --- test classifier: a modified EXISTING file is refused, a NEW one allowed, for every pattern
git checkout -q -f --detach "$base"; git clean -fdq
mkdir -p tests/fx testdata golden lib; for f in lib/a_spec.rb lib/test_x.py testdata/in.json golden/out.txt tests/fx/z.txt lib/run-selftest.sh lib/mod.test.ts; do echo a > "$f"; done
git add -A; git commit -qm patterns; base=$(git rev-parse HEAD)
for f in lib/a_spec.rb lib/test_x.py testdata/in.json golden/out.txt tests/fx/z.txt lib/run-selftest.sh lib/mod.test.ts; do
  step "pm-$f" "echo b >> $f"; run_case "existing $f modified is refused" 1 "existing test modified" check
  step "pa-$f" "echo b > ${f%.*}_new.${f##*.}; mkdir -p tests; echo b > tests/new_$$.dat"; out=$(check 2>&1)
  [[ "$out" != *"${f%.*}_new"* ]] && pass=$((pass + 1)) || { echo "FAIL [new sibling of $f flagged]: $out"; bad=$((bad + 1)); }
done
step pn 'echo b > lib/b_spec.rb; echo b > lib/test_y.py; echo b > golden/new.txt'
run_case "NEW files matching the patterns are allowed" 0 "write-mask-check: ok" check
printf 'do_not_touch:\n  - registries/**\ntest_globs:\n  - "lib/**/*.chk"\n' > "$tmp/resolved-context.yaml"
git checkout -q -f --detach "$base"; mkdir -p lib/q; echo a > lib/q/k.chk; git add -A; git commit -qm chk; base=$(git rev-parse HEAD); echo b >> lib/q/k.chk; git add -A; git commit -qm chk2
run_case "context test_globs protects a custom test" 1 "existing test modified" check
printf 'do_not_touch:\n  - registries/**\nlanguages: [go, zig]\n' > "$tmp/resolved-context.yaml"
run_case "unknown language without test_globs refused" 2 "language 'zig'" check
printf 'do_not_touch:\n  - registries/**\nlanguages: [go, zig]\ntest_globs: [zig/**]\n' > "$tmp/resolved-context.yaml"
run_case "unknown language with test_globs accepted" 0 "write-mask-check: ok" check
cp "$tmp/ctx.yaml" "$tmp/resolved-context.yaml"
git checkout -q -f --detach "$(git rev-list --max-parents=0 HEAD | head -1)"; base=$(git rev-parse HEAD)

# MUTATION: skip the deleted-file branch (D never counts as a change to an existing test); the delete case must go red.
mut="$tmp/mut.sh"; sed "s/elif st in 'MDT' and/elif st in 'MT' and/" "$probe" > "$mut"
if cmp -s "$probe" "$mut"; then echo "FAIL [mutation did not apply]"; bad=$((bad + 1)); else
  step d1 'git rm -q src/core_test.go'
  out="$(bash "$mut" --base "$base" --head HEAD 2>&1)"; rc=$?
  if [[ $rc -eq 0 ]]; then pass=$((pass + 1)); else echo "FAIL [mutation not detected as a miss]: rc=$rc $out"; bad=$((bad + 1)); fi
  [[ $rc -eq 0 ]] && echo "MUTATION-RED: deleted-branch-skipped"
  # and the real probe still catches it, so the case above is not vacuous
  run_case "mutant is caught by the real case" 1 "existing test deleted" check
fi


# MUTATIONS of the three fail-open fixes: each must make its case go red (rc changes), proving the case is not vacuous.
mutate() { # name sed-expr want-rc-under-mutant  then a command (the case) on the mutated probe via $mut
  local name=$1 expr=$2 want=$3; shift 3
  sed "$expr" "$probe" > "$mut"
  if cmp -s "$probe" "$mut"; then echo "FAIL [mutation $name did not apply]"; bad=$((bad + 1)); return; fi
  local out rc; out="$("$@" 2>&1)"; rc=$?
  if [[ $rc -eq $want ]]; then pass=$((pass + 1)); else echo "FAIL [mutant $name: want rc=$want, got $rc]: $out"; bad=$((bad + 1)); fi
  [[ $rc -eq $want ]] && echo "MUTATION-RED: ${name// /-}"
}
printf 'do_not_touch:\n  - regsitries/**\n' > "$tmp/resolved-context.yaml"
step mm 'echo b >> registries/x.yaml'
mutate "no base-tree check" 's/if not new_ok and not any/if False and not any/' 0 bash "$mut" --base "$base" --head HEAD
cp "$tmp/ctx.yaml" "$tmp/resolved-context.yaml"
mutate "stdin accepts non-NUL" "s/if b'.0' not in data or not data.endswith(b'.0'):/if False:/" 0 bash -c "git diff --name-status '$base' HEAD | bash '$mut' --diff-stdin --base '$base'"
git checkout -q -f --detach "$base"; mkdir -p testdata; echo a > testdata/q.json; git add -A; git commit -qm td; base=$(git rev-parse HEAD); echo b >> testdata/q.json; git add -A; git commit -qm td2
mutate "no testdata pattern" "s/|testdata)\//)\//g" 0 bash "$mut" --base "$base" --head HEAD

echo "write-mask-check-selftest: $pass ok, $bad failed"
[[ $bad -eq 0 ]]
