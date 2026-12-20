#!/usr/bin/env bash
# suite-input-closure-selftest.sh -- scripts/suite-input-closure.py, the ADVISORY static closure of a suite's inputs, on a
# fixture repo. Cases: a `source` chain (a -> b -> c), an invoked script through `$here/..` and `${VAR:-$here/..}`, a fixture
# directory by literal path, a python import of a repo module, an unrelated file left OUT, a dynamic read (find over the
# root, a glob over the root, git ls-files) staying `.` with its reason, a selftest naming a sibling selftest not followed,
# --check-measured (a measured path the proposal misses -> exit 1, a covered one -> exit 0), and a mutation proof: the
# closure with its transitive-follow step dropped must turn the chain cases RED.
# Hermetic: git init in a mktemp dir, no network. SIC=<path> runs another copy of the script (mutation proofs).
# derived-from: the suite-input-closure.py header (what it follows, when it stays `.`) -- candidate, pinning: false, ttl: 2027-06-30
# Exit: 0 all ok - 1 a case failed - 2 cannot run. Final line: "<N> ok, <M> failed".
set -uo pipefail
umask 022
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
sic="${SIC:-$here/scripts/suite-input-closure.py}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/sic-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }

fx="$tmp/repo"; mkdir -p "$fx"/{suites,lib,tools,fixtures/data,benchmarks,other}
cd "$fx" || exit 2
mkdir -p sub data
git init -q . 2>/dev/null || exit 2
cat >suites/chain-selftest.sh <<'S'
#!/usr/bin/env bash
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$here/lib/a.sh"
S
printf '. "$(dirname "${BASH_SOURCE[0]}")/b.sh"\n' >lib/a.sh
printf 'source lib/c.sh\n' >lib/b.sh
printf 'echo c\n' >lib/c.sh
cat >suites/invoke-selftest.sh <<'S'
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tool="${TOOL:-$here/tools/run.sh}"
bash "$tool" fixtures/data
S
printf 'cat "$1/x.txt"\n' >tools/run.sh
echo x >fixtures/data/x.txt
cat >suites/py-selftest.sh <<'S'
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
python3 -I -B "$here/tools/main.py"
S
printf 'import helper\nimport os\nprint(helper.X)\n' >tools/main.py
printf 'X = 1\n' >tools/helper.py
cat >suites/dynamic-selftest.sh <<'S'
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
find "$root" -name '*.sh' | wc -l
S
cat >suites/glob-selftest.sh <<'S'
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for f in "$root"/*; do echo "$f"; done
S
cat >suites/gitls-selftest.sh <<'S'
git ls-files | wc -l
S
cat >suites/sibling-selftest.sh <<'S'
# runs nothing else, but names a sibling suite in a message
echo "see suites/chain-selftest.sh"
S
cat >suites/varenv-selftest.sh <<'S'
X=$FOO
cat "$X/data.txt"
S
cat >suites/home-selftest.sh <<'S'
bash "$HOME/y.sh"
S
cat >suites/rootok-selftest.sh <<'S'
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$root/lib/c.sh"
S
cat >suites/nonlit-selftest.sh <<'S'
bash tools/run.sh "$x"
S
cat >suites/cmdsub-selftest.sh <<'S'
bash tools/run.sh "$(find fixtures -name a.txt)"
S
cat >suites/litarg-selftest.sh <<'S'
bash tools/run.sh fixtures/a.txt
S
cat >suites/scratcharg-selftest.sh <<'S'
s="$(mktemp -d)"
bash tools/run.sh "$s"
S
cat >suites/blunt-cat-version-selftest.sh <<'S'
cat VERSION
S
cat >suites/blunt-cat-env-selftest.sh <<'S'
cat .env
S
cat >suites/blunt-pyopen-selftest.sh <<'S'
python3 -c "print(open('VERSION').read())"
S
cat >suites/blunt-cd-selftest.sh <<'S'
cd sub; cat in.txt
S
cat >suites/blunt-cddirname-selftest.sh <<'S'
cd "$(dirname "$0")/../.."; cat VERSION
S
cat >suites/blunt-pushd-selftest.sh <<'S'
pushd sub >/dev/null
S
cat >suites/blunt-boundvar-selftest.sh <<'S'
n=a; cat data/$n.json
S
cat >suites/blunt-gitleaks-selftest.sh <<'S'
gitleaks detect --no-git
S
cat >suites/blunt-tool-make-selftest.sh <<'S'
make -C lib all
S
cat >suites/blunt-gitlog-selftest.sh <<'S'
git log --oneline | wc -l
S
cat >suites/blunt-gitdiff-selftest.sh <<'S'
git diff HEAD --stat
S
cat >suites/blunt-gitrevparse-selftest.sh <<'S'
git rev-parse HEAD
S
cat >suites/core-cd-selftest.sh <<'S'
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$here/lib/x-selftest-core.sh"
S
printf 'cd sub\ncat in.txt\n' >lib/x-selftest-core.sh
cat >suites/core-ok-selftest.sh <<'S'
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$here/lib/ok-selftest-core.sh"
S
printf 'echo core\n' >lib/ok-selftest-core.sh
cat >suites/allow-ok-selftest.sh <<'S'
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
s="$(mktemp -d)"
echo hi | grep -c hi | wc -l >"$s/o"; cat "$s/o" | head -n 1; rm -rf "$s"
S
for t in yamllint hadolint cmake gradle mvn eslint prettier tsc; do printf '%s .\n' "$t" >"$tmp/$t.body"; cp "$tmp/$t.body" "suites/allow-$t-selftest.sh"; done
printf 'python3 -I -B -m unittest\n' >suites/allow-pym-selftest.sh
printf 'python3 -c "print(1)"\n' >suites/allow-pyc-selftest.sh
printf 'bash -c "echo hi"\n' >suites/allow-bashc-selftest.sh
printf 'tool=echo\n$tool hi\n' >suites/allow-varcmd-selftest.sh
for g in config branch stash tag remote check-attr; do printf 'git %s x\n' "$g" >"suites/allow-git-$g-selftest.sh"; done
cat >suites/stat-selftest.sh <<'S'
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ -e "$root/tools/missing.sh" ]] && echo present
test -f lib/nope.txt
S
echo a >fixtures/a.txt
echo unrelated >other/unrelated.txt
printf 'w\n' >benchmarks/w.tsv
echo 1 >VERSION; echo e >.env; echo i >sub/in.txt; echo '{}' >data/a.json

TSV="$tmp/inputs.tsv"; WT="$tmp/w.tsv"; : >"$WT"; printf 'suites/chain-selftest.sh\t1\n' >"$WT"
: >"$TSV"
for s in chain invoke py dynamic glob gitls sibling varenv home rootok nonlit cmdsub litarg scratcharg; do printf 'suites/%s-selftest.sh\t.\n' "$s" >>"$TSV"; done
for s in blunt-cat-version blunt-cat-env blunt-pyopen blunt-cd blunt-cddirname blunt-pushd blunt-boundvar blunt-gitleaks blunt-tool-make blunt-gitlog blunt-gitdiff blunt-gitrevparse; do printf 'suites/%s-selftest.sh\t.\n' "$s" >>"$TSV"; done
for s in core-cd core-ok allow-ok allow-yamllint allow-hadolint allow-cmake allow-gradle allow-mvn allow-eslint allow-prettier allow-tsc allow-pym allow-pyc allow-bashc allow-varcmd allow-git-config allow-git-branch allow-git-stash allow-git-tag allow-git-remote allow-git-check-attr stat; do printf 'suites/%s-selftest.sh\t.\n' "$s" >>"$TSV"; done
run() { python3 -I -B "$sic" --root "$fx" --tsv "$TSV" --weights "$WT" "$@"; }
row() { run "$1" 2>/dev/null | awk -F'\t' -v s="$1" '$1==s'; }
has() { [[ ";$1;" == *";$2;"* ]]; }

r="$(row suites/chain-selftest.sh)"; p="$(cut -f2 <<<"$r")"
has "$p" lib/a.sh && has "$p" lib/b.sh && has "$p" lib/c.sh && pass "source chain a -> b -> c is followed to the end" || fail "source chain" "$p"
[[ "$p" != *other* && "$p" != "." ]] && pass "an unrelated file is left out (the proposal is narrow)" || fail "narrow" "$p"
p="$(row suites/invoke-selftest.sh | cut -f2)"
has "$p" tools/run.sh && has "$p" fixtures/data && pass "invoked script via \${VAR:-\$here/..} and a fixture dir by literal path" || fail "invoke" "$p"
p="$(row suites/py-selftest.sh | cut -f2)"
has "$p" tools/main.py && has "$p" tools/helper.py && pass "a python import of a repo module is followed" || fail "python import" "$p"
for s in dynamic glob gitls; do
  r="$(row suites/$s-selftest.sh)"
  [[ "$(cut -f2 <<<"$r")" == "." && -n "$(cut -f3 <<<"$r")" ]] && pass "$s: dynamic read stays \`.\` with a reason" || fail "$s dynamic" "$r"
done
p="$(row suites/sibling-selftest.sh | cut -f2)"
has "$p" suites/chain-selftest.sh && ! has "$p" lib/c.sh && pass "a sibling selftest named in a message is an input but is not followed" || fail "sibling" "$p"

# an unbindable variable path forces `.` (an env var or a value from outside the repo is an input the scan cannot name)
for s in varenv home; do
  r="$(row suites/$s-selftest.sh)"
  [[ "$(cut -f2 <<<"$r")" == "." && "$(cut -f3 <<<"$r")" == *"unresolved variable path"* ]] && pass "$s: an unresolved \$VAR path forces \`.\` with its reason" || fail "$s unresolved var" "$r"
done
p="$(row suites/rootok-selftest.sh | cut -f2)"
has "$p" lib/c.sh && pass "source \"\$root/lib.sh\" with root bound from BASH_SOURCE still resolves" || fail "root var resolves" "$p"

# a positional-reading helper called with a non-literal argument: the helper reads a path the tool never sees
for s in nonlit cmdsub; do
  r="$(row suites/$s-selftest.sh)"
  [[ "$(cut -f2 <<<"$r")" == "." && "$(cut -f3 <<<"$r")" == *"non-literal argument to tools/run.sh"* ]] && pass "$s: a non-literal argument to a positional-reading script forces \`.\` with its reason" || fail "$s nonliteral arg" "$r"
done
for s in litarg scratcharg; do
  p="$(row suites/$s-selftest.sh | cut -f2)"
  has "$p" tools/run.sh && [[ "$p" != "." ]] && pass "$s: a literal (or mktemp scratch) argument keeps resolving" || fail "$s literal arg" "$p"
done
p="$(row suites/litarg-selftest.sh | cut -f2)"
has "$p" fixtures/a.txt && pass "litarg: the literal argument path is an input" || fail "litarg path" "$p"

# the blunt fail-closed rules: every shape that used to propose "just the suite file" now stays `.` with the rule named
blunt() { # <suite> <reason-substring> <label>
  local r; r="$(row suites/$1-selftest.sh)"
  [[ "$(cut -f2 <<<"$r")" == "." && "$(cut -f3 <<<"$r")" == *"$2"* ]] && pass "$3 forces \`.\` ($2)" || fail "blunt $1" "$r"
}
blunt blunt-cat-version "bare word names a repo path" "cat VERSION (bare file name)"
blunt blunt-cat-env "bare word names a repo path" "cat .env (bare dotfile)"
blunt blunt-pyopen "bare word names a repo path" "python open('VERSION')"
blunt blunt-cd "cd/pushd" "cd sub; cat in.txt (cd target ignored)"
blunt blunt-cddirname "cd/pushd" "cd \"\$(dirname \$0)/../..\"; cat VERSION"
blunt blunt-pushd "cd/pushd" "pushd sub"
blunt blunt-boundvar "unresolved variable path" "n=a; cat data/\$n.json (a literal-bound variable inside a path)"
blunt blunt-gitleaks "CONFIG_READERS): gitleaks" "gitleaks detect --no-git (implicit config + cwd tree)"
blunt blunt-tool-make "CONFIG_READERS): make" "make (reads its Makefile)"
blunt blunt-gitlog "git log reads history/index" "git log"
blunt blunt-gitdiff "git diff reads history/index" "git diff HEAD"
blunt blunt-gitrevparse "git rev-parse reads history/index" "git rev-parse"
p="$(row suites/rootok-selftest.sh | cut -f2)"
[[ "$p" != "." ]] && pass "the \$(cd \"\$(dirname \"\${BASH_SOURCE[0]}\")/..\" && pwd) root idiom is not a cwd change" || fail "cd idiom exempt" "$p"

# a SOURCED engine is followed whatever its name; only a registered suite that is merely named is skipped
r="$(row suites/core-cd-selftest.sh)"
[[ "$(cut -f2 <<<"$r")" == "." && "$(cut -f3 <<<"$r")" == *"lib/x-selftest-core.sh"*"cd/pushd"* ]] && pass "a sourced *-selftest-core.sh containing a cd forces \`.\` (followed by role, not skipped by name)" || fail "sourced core followed" "$r"
p="$(row suites/core-ok-selftest.sh | cut -f2)"
has "$p" lib/ok-selftest-core.sh && pass "a sourced *-selftest-core.sh with no hazard is an input of the proposal" || fail "sourced core input" "$p"
p="$(row suites/sibling-selftest.sh | cut -f2)"
[[ "$p" != *lib/a.sh* ]] && pass "a registered suite that is only NAMED in a message is not followed (its sourced lib is not an input)" || fail "named sibling skipped" "$p"

# ALLOWLIST: a command word off the short list forces `.`; the listed ones keep narrowing
p="$(row suites/allow-ok-selftest.sh | cut -f2)"
[[ "$p" != "." ]] && pass "echo/grep/wc/cat/head/rm/mktemp are on the allowlist: the suite still narrows" || fail "allowlist ok" "$p"
for t in yamllint hadolint cmake gradle mvn eslint prettier tsc; do
  r="$(row suites/allow-$t-selftest.sh)"
  [[ "$(cut -f2 <<<"$r")" == "." && "$(cut -f3 <<<"$r")" == *"unlisted command: $t"* ]] && pass "$t is not on the allowlist -> \`.\`" || fail "allowlist $t" "$r"
done
for s in pym pyc bashc; do
  r="$(row suites/allow-$s-selftest.sh)"
  [[ "$(cut -f2 <<<"$r")" == "." && "$(cut -f3 <<<"$r")" == *"unlisted command"* ]] && pass "allow-$s (python -m / python -c / bash -c) -> \`.\`" || fail "allowlist $s" "$r"
done
r="$(row suites/allow-varcmd-selftest.sh)"
[[ "$(cut -f2 <<<"$r")" == "." && "$(cut -f3 <<<"$r")" == *"variable as the command"* ]] && pass "a variable as the command word -> \`.\`" || fail "allowlist varcmd" "$r"
for g in config branch stash tag remote check-attr; do
  r="$(row suites/allow-git-$g-selftest.sh)"
  [[ "$(cut -f2 <<<"$r")" == "." && "$(cut -f3 <<<"$r")" == *"unlisted command: git"* ]] && pass "git $g (any git subcommand) -> \`.\`" || fail "git rule $g" "$r"
done

# a failed stat / test -e on a repo path is an input
p="$(row suites/stat-selftest.sh | cut -f2)"
has "$p" tools/missing.sh && pass "a failed [[ -e \$root/tools/missing.sh ]] records the path as an input" || fail "failed stat script" "$p"
has "$p" lib/nope.txt && pass "a failed test -f lib/nope.txt records the path as an input" || fail "failed stat file" "$p"

# --check-measured
printf 'suites/chain-selftest.sh\tsuites/chain-selftest.sh\tlib/a.sh\n' >"$TSV"
run --check-measured >/dev/null 2>"$tmp/m.err"; rc=$?
[[ $rc == 0 ]] && pass "check-measured: a measured file and dir the proposal's paths cover -> exit 0" || fail "check-measured covered" "rc=$rc $(tail -n 2 "$tmp/m.err")"
printf 'suites/chain-selftest.sh\tsuites/chain-selftest.sh\tother/unrelated.txt\n' >"$TSV"
run --check-measured >/dev/null 2>"$tmp/m.err"; rc=$?
[[ $rc == 1 ]] && grep -q 'STATIC-MISS.*other/unrelated.txt' "$tmp/m.err" && pass "check-measured: a measured path the proposal misses -> STATIC-MISS, exit 1" || fail "check-measured miss" "rc=$rc"
printf 'suites/chain-selftest.sh\tsuites/chain-selftest.sh\tlib/c.sh\n' >"$TSV"
run --check-measured >/dev/null 2>/dev/null; [[ $? == 0 ]] && pass "check-measured: the transitive file lib/c.sh is covered" || fail "check-measured transitive"
run --nope >/dev/null 2>&1; [[ $? == 64 ]] && pass "unknown flag -> exit 64" || fail "usage exit"

# mutation: drop the transitive step
if [[ -z "${SIC:-}" ]]; then
  mut="$tmp/mut.py"
  python3 -I -B - "$sic" "$mut" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "                todo.append(p)"
assert a in s, "mutation anchor moved"
open(sys.argv[2], "w").write(s.replace(a, "                pass", 1))
PY
  out="$(SIC="$mut" bash "$self" 2>&1)"
  grep -q '^FAIL source chain' <<<"$out" && pass "mutation: dropping the transitive-source step turns the chain case RED" || fail "mutation not RED" "$(tail -n 3 <<<"$out")"
  mut2="$tmp/mut2.py"
  python3 -I -B - "$sic" "$mut2" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "    for w in unresolved_paths(body):"
assert a in s, "mutation anchor moved"
open(sys.argv[2], "w").write(s.replace(a, "    for w in []:", 1))
PY
  out="$(SIC="$mut2" bash "$self" 2>&1)"
  grep -q '^FAIL varenv unresolved var' <<<"$out" && grep -q '^FAIL home unresolved var' <<<"$out" && pass "mutation: dropping the unresolved-variable rule turns the varenv and home cases RED" || fail "mutation 2 not RED" "$(tail -n 3 <<<"$out")"
  mut3="$tmp/mut3.py"
  python3 -I -B - "$sic" "$mut3" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "        reasons += nonliteral_args("
assert a in s, "mutation anchor moved"
open(sys.argv[2], "w").write(s.replace(a, "        reasons += [] and nonliteral_args(", 1))
PY
  out="$(SIC="$mut3" bash "$self" 2>&1)"
  grep -q '^FAIL nonlit nonliteral arg' <<<"$out" && grep -q '^FAIL cmdsub nonliteral arg' <<<"$out" && pass "mutation: dropping the non-literal-argument rule turns the nonlit and cmdsub cases RED" || fail "mutation 3 not RED" "$(tail -n 3 <<<"$out")"
  mut4="$tmp/mut4.py"
  python3 -I -B - "$sic" "$mut4" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "    if CD_CMD.search(nb) or"
assert a in s, "mutation anchor moved"
open(sys.argv[2], "w").write(s.replace(a, "    if False and CD_CMD.search(nb) or", 1))
PY
  out="$(SIC="$mut4" bash "$self" 2>&1)"
  grep -q '^FAIL blunt blunt-cd ' <<<"$out" && grep -q '^FAIL blunt blunt-pushd' <<<"$out" && pass "mutation: dropping the cd rule turns the cd, cddirname and pushd cases RED" || fail "mutation 4 not RED" "$(tail -n 3 <<<"$out")"
  mut5="$tmp/mut5.py"
  python3 -I -B - "$sic" "$mut5" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "    if bare:\n"
assert a in s, "mutation anchor moved"
open(sys.argv[2], "w").write(s.replace(a, "    if False and bare:\n", 1))
PY
  out="$(SIC="$mut5" bash "$self" 2>&1)"
  grep -q '^FAIL blunt blunt-cat-version' <<<"$out" && grep -q '^FAIL blunt blunt-cat-env' <<<"$out" && pass "mutation: dropping the bare-name rule turns the cat VERSION, cat .env and python open cases RED" || fail "mutation 5 not RED" "$(tail -n 3 <<<"$out")"

  mut6="$tmp/mut6.py"
  python3 -I -B - "$sic" "$mut6" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "    out += allowlist_reasons(repo, body, py)"
assert a in s, "mutation anchor moved"
open(sys.argv[2], "w").write(s.replace(a, "    out += []", 1))
PY
  out="$(SIC="$mut6" bash "$self" 2>&1)"
  grep -q '^FAIL allowlist yamllint' <<<"$out" && grep -q '^FAIL allowlist tsc' <<<"$out" && grep -q '^FAIL allowlist pym' <<<"$out" && pass "mutation: dropping the command allowlist turns the yamllint, tsc and python -m cases RED" || fail "mutation 6 not RED" "$(tail -n 3 <<<"$out")"
  mut7="$tmp/mut7.py"
  python3 -I -B - "$sic" "$mut7" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = '            if not GIT_READ.search(body):\n                add("unlisted command: git'
assert a in s, "mutation anchor moved"
open(sys.argv[2], "w").write(s.replace(a, '            if False:\n                add("unlisted command: git', 1))
PY
  out="$(SIC="$mut7" bash "$self" 2>&1)"
  grep -q '^FAIL git rule config' <<<"$out" && grep -q '^FAIL git rule stash' <<<"$out" && pass "mutation: dropping the any-git-subcommand rule turns the git config/stash cases RED" || fail "mutation 7 not RED" "$(tail -n 3 <<<"$out")"
  mut8="$tmp/mut8.py"
  python3 -I -B - "$sic" "$mut8" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = '    nb = CD_IDIOM.sub("", body)'
assert a in s, "mutation anchor moved"
open(sys.argv[2], "w").write(s.replace(a, "    nb = body", 1))
PY
  out="$(SIC="$mut8" bash "$self" 2>&1)"
  grep -q '^FAIL cd idiom exempt' <<<"$out" && pass "mutation: dropping the cd-idiom exemption turns the root-idiom case RED" || fail "mutation 8 not RED" "$(tail -n 3 <<<"$out")"
  mut9="$tmp/mut9.py"
  python3 -I -B - "$sic" "$mut9" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "p != suite and p in REGISTERED and not FOLLOW_SELFTESTS and not invoked_as_script(body, p)"
assert a in s, "mutation anchor moved"
open(sys.argv[2], "w").write(s.replace(a, '"-selftest" in os.path.basename(p) and p != suite and not FOLLOW_SELFTESTS', 1))
PY
  out="$(SIC="$mut9" bash "$self" 2>&1)"
  grep -q '^FAIL sourced core followed' <<<"$out" && pass "mutation: restoring the name-based -selftest skip turns the sourced-core case RED" || fail "mutation 9 not RED" "$(tail -n 3 <<<"$out")"
  mut10="$tmp/mut10.py"
  python3 -I -B - "$sic" "$mut10" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "    for p, k in failed_stat_paths(repo, rel_file, body).items():"
assert a in s, "mutation anchor moved"
open(sys.argv[2], "w").write(s.replace(a, "    for p, k in {}.items():", 1))
PY
  out="$(SIC="$mut10" bash "$self" 2>&1)"
  grep -q '^FAIL failed stat script' <<<"$out" && pass "mutation: dropping the failed-stat input turns the stat case RED" || fail "mutation 10 not RED" "$(tail -n 3 <<<"$out")"
fi
echo "$ok ok, $bad failed"
[[ $bad == 0 && $ok -gt 0 ]]
