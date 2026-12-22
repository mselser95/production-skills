#!/usr/bin/env bash
# changeset-check-selftest.sh -- proves the monorepo root's changeset gate (scripts/changeset-check.mjs, node stdlib only).
# Each rule is proven on a scratch workspace: a GREEN control first (valid changeset + a changed package src), then ONE mutation
# per rule that must turn it RED with the rule's own message: missing changeset, unknown package, invalid bump, malformed
# frontmatter, duplicated package, empty summary. A `ignore` entry in config.json must exempt a package (green).
# Hermetic: no network, no docker; git (and make, when present) on PATH. Needs node >=24. Final line: `<N> ok, <M> failed`. Exit 0 ok (or SKIP without node outside CI), 1 failed (also: no node under CI=true).
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
mod="$here/prod-new/modules/monorepo-root"
chk="$mod/scripts/changeset-check.mjs"
if ! command -v node >/dev/null; then
  # no node: outside CI the suite cannot run and says so (exit 0, never a silent pass); under CI a missing node is a failure, never a skip
  if [ "${CI:-}" = true ]; then echo "FAIL node not found (CI=true: the suite must run)"; echo "0 ok, 1 failed"; exit 1; fi
  echo "SKIP: node not found"; echo "0 ok, 0 failed, 1 skipped"; exit 0
fi
[ -f "$chk" ] || { echo "missing $chk" >&2; exit 2; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0; skipped=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1"; }
# no node under CI=true is a FAILURE, outside CI a loud SKIP with exit 0 (a PATH without node: the one place a node is not wanted)
if [ "${CHANGESET_NESTED:-}" != 1 ]; then
  bash_bin="$(command -v bash)"; mkdir -p "$tmp/empty"
  out="$(env -i PATH="$tmp/empty" CI=true CHANGESET_NESTED=1 "$bash_bin" "${BASH_SOURCE[0]}" 2>&1)"; rc=$?
  if [ "$rc" -eq 1 ] && grep -q '^FAIL node not found' <<<"$out"; then pass "no node under CI=true fails (exit 1)"; else fail "no node under CI=true (exit $rc; $out)"; fi
  out="$(env -i PATH="$tmp/empty" CHANGESET_NESTED=1 "$bash_bin" "${BASH_SOURCE[0]}" 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ] && grep -q '^SKIP: node not found' <<<"$out"; then pass "no node outside CI is a loud SKIP (exit 0)"; else fail "no node outside CI (exit $rc; $out)"; fi
fi

# mk <dir>: a workspace with two packages and one valid changeset
mk() {
  local w="$1"; mkdir -p "$w/packages/ui/src" "$w/packages/tokens/src" "$w/.changeset"
  printf 'packages:\n  - packages/*\n' >"$w/pnpm-workspace.yaml"
  printf '{"name":"@x/ui"}\n' >"$w/packages/ui/package.json"
  printf '{"name":"@x/tokens"}\n' >"$w/packages/tokens/package.json"
  printf '{"ignore":[]}\n' >"$w/.changeset/config.json"
  printf -- '---\n"@x/ui": minor\n"@x/tokens": patch\n---\n\nAdds a button.\n' >"$w/.changeset/a.md"
  printf 'packages/ui/src/button.tsx\npackages/tokens/src/c.ts\n' >"$w/changed.txt"
}
run() { node "$chk" --root "$1" --changed "$1/changed.txt" 2>&1; }

# expect <name> <dir> <want-exit> <needle>
expect() {
  local out rc
  out="$(run "$2")"; rc=$?
  if [ "$rc" -eq "$3" ] && { [ -z "$4" ] || grep -qF -- "$4" <<<"$out"; }; then pass "$1"; else fail "$1 (exit $rc, want $3; $out)"; fi
}

w="$tmp/ctl"; mk "$w"; expect "control: valid changeset covering both changed packages is green" "$w" 0 "ok"

w="$tmp/m1"; mk "$w"; printf -- '---\n"@x/ui": minor\n---\n\nx\n' >"$w/.changeset/a.md"
expect "mutant: changed package without a changeset is RED" "$w" 1 "package @x/tokens"

w="$tmp/m2"; mk "$w"; printf -- '---\n"@x/ui": minor\n"@x/tokens": patch\n"@x/ghost": patch\n---\n\nx\n' >"$w/.changeset/a.md"
expect "mutant: unknown package is RED" "$w" 1 "unknown package @x/ghost"

w="$tmp/m3"; mk "$w"; printf -- '---\n"@x/ui": huge\n"@x/tokens": patch\n---\n\nx\n' >"$w/.changeset/a.md"
expect "mutant: invalid bump kind is RED" "$w" 1 'invalid bump "huge"'

w="$tmp/m4"; mk "$w"; printf '"@x/ui": minor\n"@x/tokens": patch\n\nx\n' >"$w/.changeset/a.md"
expect "mutant: missing frontmatter fence is RED" "$w" 1 "malformed frontmatter"
w="$tmp/m4b"; mk "$w"; printf -- '---\n"@x/ui" minor\n"@x/tokens": patch\n---\n\nx\n' >"$w/.changeset/a.md"
expect "mutant: frontmatter line without a colon is RED" "$w" 1 "malformed frontmatter line"

w="$tmp/m5"; mk "$w"; printf -- '---\n"@x/ui": minor\n"@x/ui": patch\n"@x/tokens": patch\n---\n\nx\n' >"$w/.changeset/a.md"
expect "mutant: duplicated package is RED" "$w" 1 "@x/ui listed twice"

w="$tmp/m6"; mk "$w"; printf -- '---\n"@x/ui": minor\n"@x/tokens": patch\n---\n\n   \n' >"$w/.changeset/a.md"
expect "mutant: empty summary is RED" "$w" 1 "empty summary"

w="$tmp/c2"; mk "$w"; rm "$w/.changeset/a.md"; printf '{"ignore":["@x/ui"]}\n' >"$w/.changeset/config.json"; printf 'packages/ui/src/button.tsx\n' >"$w/changed.txt"
expect "control: ignored packages need no changeset" "$w" 0 "ok"
w="$tmp/c3"; mk "$w"; printf 'packages/ui/README.md\n' >"$w/changed.txt"; rm "$w/.changeset/a.md"
expect "control: a change outside src/ needs no changeset" "$w" 0 "ok"

# --base path: a REAL git repo, a base commit, then a branch that changes a package src
command -v git >/dev/null || { echo "git not found" >&2; exit 2; }
g="$tmp/git"; mk "$g"; rm "$g/.changeset/a.md" "$g/changed.txt"
gi() { git -C "$g" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
gi init -q -b main && gi add -A && gi commit -q -m base || { echo "git setup failed" >&2; exit 2; }
gi checkout -q -b feat; printf 'x\n' >"$g/packages/ui/src/button.tsx"; gi add -A; gi commit -q -m change
gbase() { node "$chk" --root "$g" --base "$1" 2>&1; }
out="$(gbase main)"; rc=$?
if [ "$rc" -eq 1 ] && grep -qF "package @x/ui: packages/ui/src/button.tsx" <<<"$out"; then pass "mutant: git branch changing a package src without a changeset is RED"; else fail "git no changeset (exit $rc; $out)"; fi
printf -- '---\n"@x/ui": patch\n---\n\nFix the button.\n' >"$g/.changeset/b.md"; gi add -A; gi commit -q -m cs
out="$(gbase main)"; rc=$?
if [ "$rc" -eq 0 ] && grep -qF "ok" <<<"$out"; then pass "control: the same branch with a changeset is green"; else fail "git with changeset (exit $rc; $out)"; fi
out="$(gbase no-such-ref)"; rc=$?
if [ "$rc" -eq 2 ] && grep -qF "git diff against no-such-ref failed" <<<"$out"; then pass "mutant: unresolvable BASE fails closed (exit 2, clear message)"; else fail "unknown base (exit $rc; $out)"; fi

# --- hardening: injection, option smuggling, renames, shipped paths, private packages, the CI checkout ---
# a --base that is an option or carries shell syntax is refused (exit 2) before git runs, and git writes nothing
rm -f /tmp/PWN-cs-$$ "$tmp/MAKE_INJECTED"
out="$(node "$chk" --root "$g" --base "--output=/tmp/PWN-cs-$$" 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && grep -qF "not a plain git ref" <<<"$out" && [ ! -e "/tmp/PWN-cs-$$" ]; then pass "mutant: --base '--output=...' is refused and no file is written"; else fail "option smuggling (exit $rc; $out)"; fi
out="$(node "$chk" --root "$g" --base 'main;touch /tmp/PWN-cs-'$$ 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && grep -qF "not a plain git ref" <<<"$out" && [ ! -e "/tmp/PWN-cs-$$" ]; then pass "mutant: --base with ';' is refused and nothing runs"; else fail "semicolon base (exit $rc; $out)"; fi
out="$(node "$chk" --root "$g" --base 'a..b' 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && grep -qF "not a plain git ref" <<<"$out"; then pass "mutant: --base with '..' is refused"; else fail "dotdot base (exit $rc; $out)"; fi
# the same through make: the value must reach the script as data, never the recipe's shell
if command -v make >/dev/null; then
  mk2="$tmp/mkcase"; mkdir -p "$mk2/scripts"; cp "$chk" "$mk2/scripts/"; cp -R "$g/." "$mk2/"
  out="$(cd "$mk2" && make -f "$mod/Makefile" changeset-check BASE='origin/x;echo${IFS}MAKE_INJECTED' 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && grep -qF "not a plain git ref" <<<"$out" && ! grep -qx "MAKE_INJECTED" <<<"$out"; then pass "mutant: make BASE='x;echo..' fails with a clear message and the echo does not run"; else fail "make injection (exit $rc; $out)"; fi
  (cd "$mk2" && make -f "$mod/Makefile" changeset-check BASE='origin/x;touch INJECTED_FILE' >/dev/null 2>&1)
  if [ ! -e "$mk2/INJECTED_FILE" ]; then pass "mutant: make BASE='x;touch F' creates no file (the value never reaches a shell)"; else fail "make injection created a file"; fi
  rm -f "$tmp/I1" "$tmp/I2"
  out="$(cd "$mk2" && make -f "$mod/Makefile" changeset-check BASE='$(shell touch '"$tmp"'/I1)' 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && [ ! -e "$tmp/I1" ] && ! grep -qF "changeset-check: ok" <<<"$out"; then pass "mutant: BASE='\$(shell ...)' runs nothing and the check fails (real make)"; else fail "make \$(shell) base (exit $rc; $out)"; fi
  rm -f "$tmp/I3" "$tmp/I4"
  out="$(cd "$mk2" && make -f "$mod/Makefile" changeset-check changeset-check BASE='$(shell touch '"$tmp"'/I3)' 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && [ ! -e "$tmp/I3" ] && ! grep -qF "changeset-check: ok" <<<"$out"; then pass "mutant: two changeset-check goals with BASE='\$(shell ...)' run nothing and fail (real make)"; else fail "make double goal (exit $rc; $out)"; fi
  out="$(cd "$mk2" && make -f "$mod/Makefile" lock-check changeset-check BASE='$(shell touch '"$tmp"'/I4)' 2>&1)"; rc=$?
  if [ ! -e "$tmp/I4" ] && ! grep -qF "changeset-check: ok" <<<"$out"; then pass "mutant: lock-check changeset-check with BASE='\$(shell ...)' runs nothing (real make)"; else fail "make mixed goals (exit $rc; $out)"; fi
  out="$(cd "$mk2" && make -f "$mod/Makefile" changeset-check BASE='$(BASE2)' BASE2='$(shell touch '"$tmp"'/I2)' 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && [ ! -e "$tmp/I2" ] && ! grep -qF "changeset-check: ok" <<<"$out"; then pass "mutant: indirect BASE='\$(BASE2)' runs nothing and the check fails (real make)"; else fail "make indirect \$(shell) base (exit $rc; $out)"; fi
  out="$(cd "$mk2" && make -f "$mod/Makefile" changeset-check BASE= 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ]; then pass "mutant: make BASE= (empty) fails, never ok"; else fail "make empty base (exit $rc; $out)"; fi
  out="$(cd "$mk2" && make -f "$mod/Makefile" changeset-check BASE=main 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ] && grep -qF "ok" <<<"$out"; then pass "control: make BASE=main reaches the script and is green"; else fail "make control (exit $rc; $out)"; fi
elif [ "${CI:-}" = true ]; then fail "make not found (CI=true: the make cases must run)"
else
  # without make each make case is listed as SKIP and the summary says so (`N ok, 0 failed, 8 skipped`)
  for c in "x;echo" "x;touch F" "BASE=\$(shell)" "two goals" "lock-check goal" "indirect BASE" "empty BASE" "control BASE=main"; do skipped=$((skipped + 1)); echo "SKIP make case $c (make not found)"; done
fi

# renames: moving a src file OUT of a package is a change to that package (--no-renames lists the old path)
r="$tmp/ren"; mk "$r"; rm "$r/.changeset/a.md" "$r/changed.txt"; mkdir -p "$r/packages/tokens/src"
printf 'x\n' >"$r/packages/ui/src/mv.ts"
ri() { git -C "$r" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
ri init -q -b main && ri add -A && ri commit -q -m base; ri checkout -q -b feat
git -C "$r" mv packages/ui/src/mv.ts packages/tokens/src/mv.ts; ri commit -q -am move
out="$(node "$chk" --root "$r" --base main 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && grep -qF "package @x/ui: packages/ui/src/mv.ts" <<<"$out"; then pass "mutant: moving a src file out of a package needs that package's changeset (no rename detection)"; else fail "rename (exit $rc; $out)"; fi

# shipped paths: package.json and other non-src files count; docs and tests do not
w="$tmp/s1"; mk "$w"; rm "$w/.changeset/a.md"; printf 'packages/ui/package.json\n' >"$w/changed.txt"
expect "mutant: a package.json change without a changeset is RED" "$w" 1 "package @x/ui: packages/ui/package.json"
w="$tmp/s2"; mk "$w"; rm "$w/.changeset/a.md"; printf 'packages/ui/dist-config/x.json\n' >"$w/changed.txt"
expect "mutant: a non-src shipped file (any path under the package) is RED" "$w" 1 "package @x/ui"
w="$tmp/s3"; mk "$w"; rm "$w/.changeset/a.md"; printf 'packages/ui/docs/a.txt\npackages/ui/test/a.ts\npackages/ui/tests/a.ts\npackages/ui/src/a.test.ts\npackages/ui/src/a.spec.tsx\npackages/ui/CHANGELOG.md\n' >"$w/changed.txt"
expect "control: docs, tests and markdown need no changeset" "$w" 0 "ok"

w="$tmp/s4"; mk "$w"; rm "$w/.changeset/a.md"; printf 'packages/ui/src/test/util.js\n' >"$w/changed.txt"
expect "mutant: a runtime src/test/util.js (exclusion anchored at the package root) is RED" "$w" 1 "package @x/ui"
w="$tmp/s5"; mk "$w"; rm "$w/.changeset/a.md"; printf 'packages/ui/test/x.test.js\n' >"$w/changed.txt"
expect "control: packages/ui/test/x.test.js needs no changeset" "$w" 0 "ok"
out="$(node "$chk" --root "$w" --base '' 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && grep -qF "not a plain git ref" <<<"$out"; then pass "mutant: an empty --base is an error, never ok"; else fail "empty base (exit $rc; $out)"; fi

# private packages are checked like any other; the only opt-out is an explicit `ignore` entry
w="$tmp/p1"; mk "$w"; rm "$w/.changeset/a.md"; printf '{"name":"@x/ui","private":true}\n' >"$w/packages/ui/package.json"; printf 'packages/ui/src/button.tsx\n' >"$w/changed.txt"
expect "mutant: a private package without a changeset is RED" "$w" 1 "package @x/ui"
w="$tmp/p2"; mk "$w"; rm "$w/.changeset/a.md"; printf '{"name":"@x/ui","private":true}\n' >"$w/packages/ui/package.json"; printf 'packages/ui/src/button.tsx\n' >"$w/changed.txt"
printf '{"ignore":["@x/ui"]}\n' >"$w/.changeset/config.json"
expect "control: a private package listed in ignore is skipped and named" "$w" 0 "skipped @x/ui"
w="$tmp/p3"; mk "$w"; printf '{"ignore":["@x/ghost"]}\n' >"$w/.changeset/config.json"
expect "mutant: an ignore entry naming no workspace package is RED (stale opt-out)" "$w" 1 "@x/ghost, which matches no workspace package"
w="$tmp/p4"; mk "$w"; rm "$w/.changeset/a.md"; printf '{"ignore":["@x/ui"]}\n' >"$w/.changeset/config.json"; printf 'packages/ui/src/a.ts\npackages/tokens/src/c.ts\n' >"$w/changed.txt"
expect "mutant: ignoring one package does not skip another changed package (RED)" "$w" 1 "package @x/tokens"
expect "skip names are printed on the failure path too" "$w" 1 "skipped @x/ui"
w="$tmp/g1"; mk "$w"; rm "$w/.changeset/a.md"; printf '{"ignore":["@x/t*"]}\n' >"$w/.changeset/config.json"; printf 'packages/tokens/src/c.ts\n' >"$w/changed.txt"
expect "control: an ignore glob skips every matching package and names them" "$w" 0 "skipped @x/tokens"
w="$tmp/g2"; mk "$w"; printf '{"ignore":["@y/*"]}\n' >"$w/.changeset/config.json"
expect "mutant: an ignore glob matching no package is RED (stale)" "$w" 1 "@y/*, which matches no workspace package"
w="$tmp/n1"; mk "$w"; printf '{"private":true}\n' >"$w/packages/ui/package.json"
expect "mutant: a package.json without a name is RED" "$w" 1 "packages/ui/package.json: no \"name\""
w="$tmp/n2"; mk "$w"; printf '{"name":"@x/ui"}\n' >"$w/packages/tokens/package.json"
expect "mutant: two packages with the same name is RED" "$w" 1 "package name @x/ui is used twice"
w="$tmp/n3"; mk "$w"; printf 'packages:\n  - packages/**\n' >"$w/pnpm-workspace.yaml"
expect "mutant: a workspace that discovers zero packages is RED" "$w" 1 "0 packages is not a check"
w="$tmp/n4"; mk "$w"; out="$(node "$chk" --root "$w" --changed-file "$w/changed.txt" 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && grep -qF "unknown argument" <<<"$out"; then pass "mutant: an unknown flag is a usage error (exit 2)"; else fail "unknown flag (exit $rc; $out)"; fi
w="$tmp/a1"; mk "$w"; printf '{"ignore":["*"]}\n' >"$w/.changeset/config.json"
expect "mutant: an ignore list that skips every package is RED" "$w" 1 "none is left to check"
w="$tmp/a2"; mk "$w"; printf '{"ignore":[123]}\n' >"$w/.changeset/config.json"
expect "mutant: a non-string ignore entry is a clean usage error (exit 2)" "$w" 2 "ignore must be an array of strings"

# the CI checkout, simulated: a PR merge commit (first parent = base tip) cloned shallow at the workflow's fetch-depth, base ref NOT fetched
depth="$(sed -n 's/^ *fetch-depth: *\([0-9][0-9]*\) *$/\1/p' "$mod/.github/workflows/monorepo-ci.yml" | sed -n 1p)"
up="$tmp/up"; mk "$up"; rm "$up/.changeset/a.md" "$up/changed.txt"
ui() { git -C "$up" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
ui init -q -b main && ui add -A && ui commit -q -m base; ui checkout -q -b pr
for i in 1 2 3; do printf "$i\n" >"$up/packages/tokens/src/n$i.ts"; ui add -A; ui commit -q -m "pr$i"; done
ui checkout -q main; printf 'm\n' >"$up/packages/ui/src/other.ts"; ui add -A; ui commit -q -m "main moves on"
ui merge -q --no-ff -m "Merge pr" pr
ci_run() { # <clone-name> -> exit code and output of the step's command on a shallow clone of the merge commit
  local c="$tmp/$1"; git clone -q --depth "${depth:-2}" "file://$up" "$c" 2>/dev/null || { echo "clone failed"; return 9; }
  node "$chk" --root "$c" --base 'HEAD^1' 2>&1
}
out="$(ci_run ci1)"; rc=$?
if [ "$rc" -eq 1 ] && grep -qF "package @x/tokens: packages/tokens/src/n1.ts" <<<"$out" && ! grep -qF "@x/ui" <<<"$out"; then pass "CI checkout (merge commit, depth ${depth:-2}): runs, RED for the PR's own change, ignores what main moved on to"; else fail "ci shallow red (depth ${depth:-?}; exit $rc; $out)"; fi
ui checkout -q -b pr2 pr; printf -- '---\n"@x/tokens": patch\n---\n\nNew files.\n' >"$up/.changeset/t.md"; ui add -A; ui commit -q -m cs
ui checkout -q main; ui merge -q --no-ff -m "Merge pr2" pr2
out="$(ci_run ci2)"; rc=$?
if [ "$rc" -eq 0 ] && grep -qF "ok" <<<"$out"; then pass "control: the same simulated CI checkout with a changeset is green"; else fail "ci shallow green (exit $rc; $out)"; fi
# the old shape, fetch depth 1 with a base fetch, has no merge base: documented here so the depth pin is not decoration
c1="$tmp/ci3"; git clone -q --depth 1 "file://$up" "$c1" 2>/dev/null
if ! git -C "$c1" rev-parse -q --verify 'HEAD^1' >/dev/null 2>&1; then pass "mutant: a depth-1 checkout has no HEAD^1 (the workflow must check out depth 2)"; else fail "depth 1 unexpectedly has HEAD^1"; fi

# --- p743: real mutation proofs of the gate itself. Each mutant is ONE copy of changeset-check.mjs in its OWN fresh scratch root (the proof, its crash and its
# neuter each get a new one), with ONE insert-only edit; the anchor must hit EXACTLY once, an empty or identical mutant and one that does not parse (node --check)
# are refused, and the caught check asserts the exact rc AND text of the real gate and of the degraded one. mcase runs every mutant also as a CRASH and as a NEUTER.
mobs() { local o; o="$("$@" 2>&1)"; local rc=$?; local t='~'; printf '%s|%s' "$rc" "${o//$'\n'/$t}"; }
mutant() { # name old new a.md-content(printf format) real-want mutant-want
  local md r m red=0; md="$(mktemp -d "$tmp/mp-$1.XXXXXX")" || { fail "[mutation $1]: no scratch root"; return 0; }
  mk "$md/fx"; printf '%b' "$4" >"$md/fx/.changeset/a.md"; cp "$chk" "$md/real.mjs"
  if ! OLD="$2" NEW="$3" SRC="$md/real.mjs" OUT="$md/mut.mjs" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))'; then fail "[mutation $1]: anchor not found exactly once"; return 0; fi
  if [ ! -s "$md/mut.mjs" ] || cmp -s "$md/real.mjs" "$md/mut.mjs"; then fail "[mutation $1]: the mutant is empty or identical to the original"; return 0; fi
  if ! node --check "$md/mut.mjs" >/dev/null 2>&1; then fail "[mutation $1]: the mutant does not parse"; return 0; fi
  r="$(mobs node "$md/real.mjs" --root "$md/fx" --changed "$md/fx/changed.txt")"; m="$(mobs node "$md/mut.mjs" --root "$md/fx" --changed "$md/fx/changed.txt")"
  if [ "$r" = "$5" ] && [ "$m" = "$6" ]; then red=1; fi
  if [ "$red" = 1 ]; then echo "MUTATION-RED: $1"; pass "mutation $1: real '$r', mutant '$m'"; else fail "[mutation $1 not RED]: real='$r' want '$5'; mutant='$m' want '$6'"; fi
}
mcase() { # same arguments as mutant; also a CRASH (syntax error planted on its own line) and a NEUTER (replacement == original): neither may print MUTATION-RED
  local a=("$@") o
  mutant "$@"
  a[2]="${a[2]}"$'\n@@@ ( syntax error'
  o="$(mutant "${a[@]}" 2>&1)"
  if [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]]; then pass "mutation $1: the CRASH proof is refused"; else fail "[mutation $1]: the CRASH proof was not refused: ${o:0:200}"; fi
  a=("$@"); a[2]="${a[1]}"
  o="$(mutant "${a[@]}" 2>&1)"
  if [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]]; then pass "mutation $1: the NEUTER proof is refused"; else fail "[mutation $1]: the NEUTER proof was not refused: ${o:0:200}"; fi
}
mcase unknown-package-ignored 'if (!pkgs.has(name))' 'if (false)' '---\n"@x/ui": minor\n"@x/tokens": patch\n"@x/ghost": patch\n---\n\nx\n' \
  '1|FAIL .changeset/a.md: unknown package @x/ghost~changeset-check: 1 finding(s)' '0|changeset-check: ok (1 changeset(s), 2 package(s))'
mcase invalid-bump-ignored 'if (!BUMPS.has(bump))' 'if (false)' '---\n"@x/ui": huge\n"@x/tokens": patch\n---\n\nx\n' \
  '1|FAIL .changeset/a.md: invalid bump "huge" for @x/ui (patch|minor|major)~changeset-check: 1 finding(s)' '0|changeset-check: ok (1 changeset(s), 2 package(s))'
mcase empty-summary-ignored 'if (lines.slice(close + 1).join("\n").trim() === "")' 'if (false)' '---\n"@x/ui": minor\n"@x/tokens": patch\n---\n\n   \n' \
  '1|FAIL .changeset/a.md: empty summary~changeset-check: 1 finding(s)' '0|changeset-check: ok (1 changeset(s), 2 package(s))'

if [ "$skipped" -gt 0 ]; then echo "$ok ok, $bad failed, $skipped skipped"; else echo "$ok ok, $bad failed"; fi
[ "$bad" -eq 0 ]
