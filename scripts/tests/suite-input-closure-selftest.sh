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
echo a >fixtures/a.txt
echo unrelated >other/unrelated.txt
printf 'w\n' >benchmarks/w.tsv

TSV="$tmp/inputs.tsv"; WT="$tmp/w.tsv"; : >"$WT"; printf 'suites/chain-selftest.sh\t1\n' >"$WT"
: >"$TSV"
for s in chain invoke py dynamic glob gitls sibling varenv home rootok nonlit cmdsub litarg scratcharg; do printf 'suites/%s-selftest.sh\t.\n' "$s" >>"$TSV"; done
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
fi
echo "$ok ok, $bad failed"
[[ $bad == 0 && $ok -gt 0 ]]
