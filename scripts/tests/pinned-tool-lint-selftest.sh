#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-30; pinning: false
# pinned-tool-lint-selftest.sh -- scripts/pinned-tool.sh (resolve the PINNED scanner/linter or fail loudly) and scripts/pinned-tool-lint.sh
# (a bare-name call of a pinned tool is RED). Cases: a fake tool of the WRONG version on PATH is a loud failure (rc 2, the pin and the found
# version named, never printed as a path); none at all is rc 3; the right one is found even behind a wrong one; an explicit override at the wrong
# version fails; a planted bare call is RED in 20 spellings, and the previous command-position regex (a mutant) misses most of them; comments, the helper call and an explained allowlist row are clean; a reason-less row
# is rc 2; a stale row is RED; quote-splitting, a backslash-newline and mixed case are undone first; a bundling `uses:` action is RED; shebang/.bash/.mk/.githooks files are
# in scope; an allowlist count column fails a listed file with MORE hits (each rule has a mutant proving it load-bearing); indirection is EXPECTED-MISS; the repo itself is 0 unexplained. No network, no real scanner needed.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false   # race-classes GITMAINT: no detached `git maintenance` after a fixture commit while the case copies or removes the repo
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
H="$here/scripts/pinned-tool.sh"; L="$here/scripts/pinned-tool-lint.sh"
_td="${TMPDIR:-/tmp}"; T="$(mktemp -d "${_td%/}/ptl.XXXXXX")"
# the selftest's own stderr is held in a file and replayed at exit, so a case can assert no tool errored quietly (BSD `head -c 0` did)
exec 3>&2 2> "$T/selferr"; flush() { cat "$T/selferr" >&3 2>/dev/null; : > "$T/selferr"; }
trap 'flush; rm -rf "$T"' EXIT
n=0; bad=0
check() { n=$((n+1)); if [[ "$2" != 0 ]]; then echo "FAIL: $1" >&2; bad=$((bad+1)); fi; }
pin() { awk -F'\t' -v t="$1" '$0 !~ /^#/ && $1 == t { print $2; exit }' "$here/benchmarks/tool-pins.tsv"; }
# fake <dir> <tool> <version>: a tool that reports <version> the way the real one does
fake() { mkdir -p "$1"; case "$2" in
  gitleaks)   printf '#!/bin/sh\necho "%s"\n' "$3" > "$1/$2" ;;
  actionlint) printf '#!/bin/sh\necho "%s"\necho "built with go"\n' "$3" > "$1/$2" ;;
  shellcheck) printf '#!/bin/sh\necho "ShellCheck - shell script analysis tool"\necho "version: %s"\n' "$3" > "$1/$2" ;;
esac; chmod +x "$1/$2"; }
SYS=/usr/bin:/bin
# NOSYS: the system dirs minus the three pinned tools, so "nothing installed" is true on any host (CI's ubuntu image ships shellcheck in /usr/bin)
mkdir -p "$T/nosys"; for d in /usr/bin /bin; do for f in "$d"/*; do b="${f##*/}"; case "$b" in gitleaks|actionlint|shellcheck) continue ;; esac; [[ -x "$f" && ! -d "$f" && ! -e "$T/nosys/$b" ]] && ln -s "$f" "$T/nosys/$b"; done; done
NOSYS="$T/nosys"
res() { # res <PATH> <tool> [ENV=val ...]: runs the helper; $out stdout, $err stderr, $rc
  local p="$1" t="$2"; shift 2
  env -i HOME="$T" PATH="$p" "$@" bash "$H" "$t" > "$T/out" 2> "$T/err"; rc=$?; out="$(cat "$T/out")"; err="$(cat "$T/err")"; }
has() { [[ "$1" == *"$2"* ]]; }

for tool in gitleaks actionlint shellcheck; do
  if want="$(pin "$tool")"; [[ -n "$want" ]]; then r=0; else r=1; fi; check "$tool: the registry has a pin" $r
  fake "$T/wrong/$tool" "$tool" 0.0.1; fake "$T/right/$tool" "$tool" "$want"
  res "$T/wrong/$tool:$SYS" "$tool"
  if [[ $rc -eq 2 && -z "$out" ]]; then r=0; else r=1; fi; check "$tool: wrong version on PATH -> rc 2 and no path printed (rc=$rc)" $r
  if has "$err" "$want" && has "$err" "0.0.1" && has "$err" "never used"; then r=0; else r=1; fi; check "$tool: the loud failure names the pin, the version found and the rule" $r
  if has "$err" "get it:"; then r=0; else r=1; fi; check "$tool: the failure says how to get the pin" $r
  res "$NOSYS" "$tool"
  if [[ $rc -eq 3 && -z "$out" ]] && has "$err" "$want"; then r=0; else r=1; fi; check "$tool: nothing installed -> rc 3 naming the pin" $r
  res "$T/right/$tool:$SYS" "$tool"
  if [[ $rc -eq 0 && "$out" == "$T/right/$tool/$tool" ]]; then r=0; else r=1; fi; check "$tool: the pinned binary is found (rc=$rc)" $r
  res "$T/wrong/$tool:$T/right/$tool:$SYS" "$tool"
  if [[ $rc -eq 0 && "$out" == "$T/right/$tool/$tool" ]]; then r=0; else r=1; fi; check "$tool: a wrong version first on PATH does not hide the pinned one behind it" $r
  up="$(printf '%s' "$tool" | tr '[:lower:]' '[:upper:]')"
  res "$T/right/$tool:$SYS" "$tool" "$up=$T/wrong/$tool/$tool"
  if [[ $rc -eq 2 ]] && has "$err" "is not $tool $want"; then r=0; else r=1; fi; check "$tool: an override at the wrong version fails even with the pin on PATH" $r
  res "$SYS" "$tool" "$up=$T/right/$tool/$tool"
  if [[ $rc -eq 0 && "$out" == "$T/right/$tool/$tool" ]]; then r=0; else r=1; fi; check "$tool: an override at the pin is accepted" $r
done
res "$SYS" nosuchtool; if [[ $rc -eq 64 ]]; then r=0; else r=1; fi; check "an unknown tool name is a usage error (64)" $r

# ---- the lint, on a planted tree
mkroot() { rm -rf "$T/r"; mkdir -p "$T/r/scripts" "$T/r/benchmarks"; printf '# allow\n' > "$T/r/benchmarks/pinned-tool-allow.tsv"; }
lint() { bash "$L" --root "$T/r" > "$T/lout" 2> "$T/lerr"; lrc=$?; lerr="$(cat "$T/lerr")"; }
mkroot; printf '#!/bin/bash\nGL="$(command -v gitleaks)"\n' > "$T/r/scripts/a.sh"; lint
if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/a.sh:2 names gitleaks"; then r=0; else r=1; fi; check "planted \`command -v gitleaks\` -> RED naming file:line" $r
for body in 'gitleaks detect --source .' 'x=$(actionlint -version)' 'cat f | shellcheck -' 'if shellcheck a.sh; then :; fi' 'have actionlint || exit 2' 'timeout 5 gitleaks version' ; do
  mkroot; printf '#!/bin/bash\n%s\n' "$body" > "$T/r/scripts/b.sh"; lint
  if [[ $lrc -eq 1 ]]; then r=0; else r=1; fi; check "planted bare call is RED: $body" $r
done
mkroot; printf 'all:\n\t@actionlint\n' > "$T/r/Makefile"; lint; if [[ $lrc -eq 1 ]] && has "$lerr" "Makefile:2 names actionlint"; then r=0; else r=1; fi; check "a Makefile bare call is RED" $r
mkroot; printf 'import subprocess\nsubprocess.run(["x"])\nos.system("shellcheck a.sh")\n' > "$T/r/scripts/c.py"; lint
if [[ $lrc -eq 1 ]]; then r=0; else r=1; fi; check "token-level: a tool name inside a python string is a finding (rc 1; false positives go to the allowlist)" $r
mkroot; printf '#!/bin/bash\necho "gitleaks not found"\n' > "$T/r/scripts/c2.sh"; lint
if [[ $lrc -eq 1 ]]; then r=0; else r=1; fi; check "token-level: echo text naming the tool is a finding (blunt over clever)" $r
mkroot; printf 'x: 1\n' > "$T/r/ok.txt"; mkdir -p "$T/r/.github/workflows"; printf 'steps:\n  - run: gitleaks detect\n' > "$T/r/.github/workflows/w.yaml"; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/z.sh"; lint
if [[ $lrc -eq 1 ]] && has "$lerr" ".github/workflows/w.yaml:2"; then r=0; else r=1; fi; check "a workflow yaml line naming the tool is a finding" $r
mkroot; printf '#!/bin/bash\nGL="$(bash scripts/pinned-tool.sh gitleaks)"\nX=$(bash "$here/scripts/pinned-tool.sh" shellcheck)\n"$GL" detect\nf=.gitleaks.toml; g=gitleaks.toml; h=scripts/tests/gitleaks-selftest.sh\n' > "$T/r/scripts/d.sh"; lint
if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "the helper call and dotted/dashed file names are clean (rc=$lrc: $lerr)" $r
mkroot; printf '#!/bin/bash\n# gitleaks detect is the old way\ntrue # shellcheck disable=SC2086\n' > "$T/r/scripts/cmt.sh"; lint
if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/cmt.sh:2 names gitleaks" && has "$lerr" "scripts/cmt.sh:3 names shellcheck"; then r=0; else r=1; fi; check "NO comment stripping: a comment naming a tool is a finding (allowlist it with a reason) (rc=$lrc: $lerr)" $r
mkroot; printf '#!/bin/bash\ngitleaks version\n' > "$T/r/scripts/e.sh"; printf 'scripts/e.sh\tgitleaks\tdiagnostic only, never lints with it\n' >> "$T/r/benchmarks/pinned-tool-allow.tsv"; lint
if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "an explained allowlist row makes the call clean" $r
mkroot; printf '#!/bin/bash\ngitleaks version\n' > "$T/r/scripts/e.sh"; printf 'scripts/e.sh\tgitleaks\t\n' >> "$T/r/benchmarks/pinned-tool-allow.tsv"; lint
if [[ $lrc -eq 2 ]]; then r=0; else r=1; fi; check "an allowlist row without a reason is rc 2" $r
mkroot; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/f.sh"; printf 'scripts/f.sh\tgitleaks\tnothing calls it any more\n' >> "$T/r/benchmarks/pinned-tool-allow.tsv"; lint
if [[ $lrc -eq 1 ]] && has "$lerr" "stale allowlist row"; then r=0; else r=1; fi; check "a stale allowlist row is RED" $r
mkroot; printf '#!/bin/bash\nshellcheck x.sh\n' > "$T/r/scripts/g.sh"; printf 'scripts/g.sh\tgitleaks\twrong tool for this file\n' >> "$T/r/benchmarks/pinned-tool-allow.tsv"; lint
if [[ $lrc -eq 1 ]]; then r=0; else r=1; fi; check "an allowlist row for another tool does not excuse the call" $r
# ---- every spelling a command-position regex missed (validator list), as a table: one planted line each, ALL must be RED
FORMS=(
  'command gitleaks detect' 'xargs gitleaks detect' 'xargs -n1 shellcheck' 'find . -name x -exec actionlint {} +' 'nice gitleaks detect' 'sudo gitleaks detect'
  '/opt/homebrew/bin/gitleaks detect' "bash -c 'gitleaks detect'" '"gitleaks" detect' 'FOO=1 gitleaks detect' 'env -i gitleaks detect' 'x=$(which gitleaks)'
  'command  -v shellcheck' 'GL=gitleaks; $GL detect' 'for t in gitleaks actionlint; do $t; done' 'gitleaks detect' 'x=$(actionlint -version)' 'cat f | shellcheck -'
  "sh -c \"shellcheck a.sh\"" 'timeout 5 gitleaks version'
)
formsmiss() { # formsmiss <lint script>: how many planted forms the lint does NOT flag (rc 1)
  local m=0 body
  for body in "${FORMS[@]}"; do mkroot; printf '#!/bin/bash\n%s\n' "$body" > "$T/r/scripts/f.sh"; bash "$1" --root "$T/r" > /dev/null 2>&1; [[ $? -eq 1 ]] || { m=$((m+1)); echo "  missed: $body" >&2; }; done
  echo "$m"
}
miss="$(formsmiss "$L" 2> "$T/missed")"; if [[ "$miss" == 0 ]]; then r=0; else r=1; fi; check "all ${#FORMS[@]} bare-call spellings are RED ($miss missed: $(head -c 200 "$T/missed"))" $r
for body in "${FORMS[@]}"; do mkroot; printf '#!/bin/bash\n%s\n' "$body" > "$T/r/scripts/f.sh"; lint; if [[ $lrc -eq 1 ]]; then r=0; else r=1; fi; check "form RED: $body" $r; done
# mutation: the OLD command-position regex (revert) must miss spellings, so the table above would be RED against it
cat > "$T/mut-re.txt" <<'MUT'
    t = T[i]; re = "(^|[;&|(`{!@]|\\$\\(|[[:space:]](if|elif|while|until|then|do|else|exec|have|which|time|env)|command -v|type -[a-zA-Z]+|timeout [0-9]+)[[:space:]]*" t "([[:space:]]|\\)|;|\"|$)"
MUT
awk -v f="$T/mut-re.txt" '/#M:re/ { while ((getline x < f) > 0) print x; next } { print }' "$L" > "$T/mut-lint.sh"
mm="$(formsmiss "$T/mut-lint.sh" 2>/dev/null)"; if [[ "${mm:-0}" -ge 10 ]]; then r=0; else r=1; fi; check "mutation: the old command-position regex misses >= 10 of the spellings (missed ${mm:-?}), so the table is RED against it" $r
# the sanctioned form is clean, even next to quotes/paths
mkroot; printf '#!/bin/bash\nGL="$(bash "$here/scripts/pinned-tool.sh" gitleaks)"; "$GL" detect\n' > "$T/r/scripts/g.sh"; lint
if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "the pinned-tool.sh argument is clean even quoted (rc=$lrc: $lerr)" $r
mkroot; printf '#!/bin/bash\nbash scripts/pinned-tool.sh gitleaks; gitleaks detect\n' > "$T/r/scripts/g.sh"; lint
if [[ $lrc -eq 1 ]]; then r=0; else r=1; fi; check "a bare call on the same line as a pinned-tool.sh call is still RED" $r

# ---- review round 2: quote-splitting + case-folding, uses: of a bundling action, wider file scope, count column, EXPECTED-MISS
mutof() { sed "$1" "$L" > "$2"; }   # mutof <sed expr> <out>: a mutant of the lint
mutof '/#M:qstrip/s/unq(l)/l/' "$T/mut-noq.sh"; mutof '/#M:case/s/tolower(l)/l/' "$T/mut-nocase.sh"
mutof '/#M:uses/s/usesrule(l, t)/0/' "$T/mut-nouses.sh"; mutof '/#M:count/s/-gt \${cnt\[\$k\]}/-gt 999999/' "$T/mut-nocount.sh"
missin() { # missin <lint> <relpath> <prefix> <body>...: how many planted bodies the lint does NOT flag (rc 1); one planted file each
  local lt="$1" rp="$2" pre="$3" m=0 b; shift 3
  for b in "$@"; do mkroot; mkdir -p "$(dirname "$T/r/$rp")"; printf '%s%s\n' "$pre" "$b" > "$T/r/$rp"; bash "$lt" --root "$T/r" > /dev/null 2>&1; [[ $? -eq 1 ]] || { m=$((m+1)); echo "  missed: $b" >&2; }; done
  echo "$m"
}
SH='#!/bin/bash
'
QFORMS=('g""itleaks detect' "g'i'tleaks detect" 'gi""tleaks detect' "shell''check a.sh" 'GITLEAKS detect' 'Gitleaks detect' 'ShellCheck a.sh' 'x=$(ACTIONLINT -version)')
m="$(missin "$L" scripts/q.sh "$SH" "${QFORMS[@]}" 2> "$T/missed")"; if [[ "$m" == 0 ]]; then r=0; else r=1; fi; check "all ${#QFORMS[@]} quote-split / mixed-case spellings are RED ($m missed: $(head -c 200 "$T/missed"))" $r
for b in "${QFORMS[@]}"; do mkroot; printf '%s%s\n' "$SH" "$b" > "$T/r/scripts/q.sh"; lint; if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/q.sh:2 names"; then r=0; else r=1; fi; check "quote-split/case form RED naming file:line: $b" $r; done
m="$(missin "$T/mut-noq.sh" scripts/q.sh "$SH" 'g""itleaks detect' "g'i'tleaks detect" 'gi""tleaks detect' "shell''check a.sh" 2>/dev/null)"; if [[ "${m:-0}" -ge 4 ]]; then r=0; else r=1; fi; check "mutation: without the quote-split strip the 4 split spellings are missed (missed ${m:-?}), so the table is RED against it" $r
m="$(missin "$T/mut-nocase.sh" scripts/q.sh "$SH" 'GITLEAKS detect' 'Gitleaks detect' 'ShellCheck a.sh' 'x=$(ACTIONLINT -version)' 2>/dev/null)"; if [[ "${m:-0}" -ge 4 ]]; then r=0; else r=1; fi; check "mutation: without case-folding the 4 mixed-case spellings are missed (missed ${m:-?}), so the table is RED against it" $r
mkroot; printf '#!/bin/bash\n# gitleaks in a comment\ngitlea\\\nks detect\n' > "$T/r/scripts/k.sh"; lint
if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/k.sh:3 names gitleaks"; then r=0; else r=1; fi; check "a backslash-newline split (gitlea\\<nl>ks) is joined and RED at its first line" $r
mkroot; printf 'all:\n\t$(GITLEAKS) detect\n' > "$T/r/Makefile"; lint; if [[ $lrc -eq 1 ]] && has "$lerr" "Makefile:2 names gitleaks"; then r=0; else r=1; fi; check "a Makefile \$(GITLEAKS) is RED (case-folded)" $r
mkroot; printf '#!/bin/bash\nGL="$(bash scripts/pinned-tool.sh GitLeaks)"\n' > "$T/r/scripts/p.sh"; lint; if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "the pinned-tool.sh argument stays clean when mixed-case (rc=$lrc: $lerr)" $r
# uses: of an action that bundles a pinned tool (owner/repo component), RED even where the bare-name regex sees a glued word
UFORMS=('  - uses: koalaman/shellcheck-precommit@v1' '  - uses: reviewdog/action-actionlint@v1' "  - uses: 'reviewdog/action-actionlint@abc123'" '      uses: owner/my-shellcheck-wrapper@v2' '  - uses: gitleaks/gitleaks-action@v2' '  - uses: Owner/GitLeaks-Scan@v1')
m="$(missin "$L" .github/workflows/u.yaml $'jobs:\n' "${UFORMS[@]}" 2> "$T/missed")"; if [[ "$m" == 0 ]]; then r=0; else r=1; fi; check "all ${#UFORMS[@]} bundling \`uses:\` actions are RED ($m missed: $(head -c 200 "$T/missed"))" $r
m="$(missin "$T/mut-nouses.sh" .github/workflows/u.yaml $'jobs:\n' '  - uses: koalaman/shellcheck-precommit@v1' '  - uses: reviewdog/action-actionlint@v1' 2>/dev/null)"; if [[ "${m:-0}" -ge 2 ]]; then r=0; else r=1; fi; check "mutation: without the uses: rule shellcheck-precommit and action-actionlint are missed (missed ${m:-?}), so the rows are RED against it" $r
for b in '  - uses: actions/checkout@v4' '  - uses: someorg/shellchecker@v1' '  - uses: ./.github/actions/setup'; do
  mkroot; mkdir -p "$T/r/.github/workflows"; printf 'jobs:\n%s\n' "$b" > "$T/r/.github/workflows/u.yaml"; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/z.sh"; lint
  if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "a uses: line without a tool component is clean: $b (rc=$lrc: $lerr)" $r
done
mkroot; mkdir -p "$T/r/.github/workflows"; printf 'jobs:\n  - uses: koalaman/shellcheck-precommit@v1\n' > "$T/r/.github/workflows/u.yaml"; printf '.github/workflows/u.yaml\tshellcheck\tCI step\t1\n' >> "$T/r/benchmarks/pinned-tool-allow.tsv"; lint
if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "an allowlist row (with count) excuses a bundling uses: action (rc=$lrc: $lerr)" $r
# file scope: shebang, .bash, .mk, .githooks/*, .github/**/*.sh; text files without a shell shebang and prod-new/** stay out
for spec in 'bin/tool|#!/usr/bin/env bash' 'bin/tool2|#!/bin/sh' 'bin/py|#!/usr/bin/env python3' 'lib/x.bash|' 'build/rules.mk|' '.githooks/pre-commit|' '.github/workflows/run.sh|' 'deep/er/Makefile|'; do
  rp="${spec%%|*}"; sb="${spec#*|}"; mkroot; mkdir -p "$(dirname "$T/r/$rp")"; { [[ -z "$sb" ]] || printf '%s\n' "$sb"; printf 'gitleaks detect\n'; } > "$T/r/$rp"; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/z.sh"; lint
  if [[ $lrc -eq 1 ]] && has "$lerr" "$rp:"; then r=0; else r=1; fi; check "scope: $rp is scanned (rc=$lrc)" $r
done
for spec in 'docs/note.txt|' 'bin/data|' 'bin/node.js|#!/usr/bin/env node' 'prod-new/template/x.sh|#!/bin/bash' 'scripts/tests/fixtures/f.sh|#!/bin/bash'; do
  rp="${spec%%|*}"; sb="${spec#*|}"; mkroot; mkdir -p "$(dirname "$T/r/$rp")"; { [[ -z "$sb" ]] || printf '%s\n' "$sb"; printf 'gitleaks detect\n'; } > "$T/r/$rp"; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/z.sh"; lint
  if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "scope: $rp is not scanned (rc=$lrc: $lerr)" $r
done
# count column: a row excuses at most N hits; MORE is RED, fewer or equal is clean, no count is whole-file (as before), a non-integer is rc 2
cmk() { mkroot; printf '#!/bin/bash\ngitleaks version\nx=$(gitleaks --help)\n' > "$T/r/scripts/n.sh"; printf 'scripts/n.sh\tgitleaks\tdiagnostic\t%s\n' "$1" >> "$T/r/benchmarks/pinned-tool-allow.tsv"; }
cmk 1; lint; if [[ $lrc -eq 1 ]] && has "$lerr" "2 occurrences, its allowlist row excuses 1"; then r=0; else r=1; fi; check "a listed file with MORE hits than its count is RED (rc=$lrc: $lerr)" $r
cmk 2; lint; if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "hits == count is clean (rc=$lrc: $lerr)" $r
cmk 5; lint; if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "hits < count is clean (rc=$lrc: $lerr)" $r
cmk ''; lint; if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "an empty count column is whole-file, as before (rc=$lrc: $lerr)" $r
cmk x; lint; if [[ $lrc -eq 2 ]] && has "$lerr" "not an integer"; then r=0; else r=1; fi; check "a non-integer count is rc 2 (rc=$lrc: $lerr)" $r
cmk 1; bash "$T/mut-nocount.sh" --root "$T/r" > /dev/null 2>&1; if [[ $? -eq 0 ]]; then r=0; else r=1; fi; check "mutation: without the count check the 2-hits-vs-1 file passes, so the case above is RED against it" $r
cmk 2; cout="$(bash "$L" --root "$T/r" --counts 2>/dev/null)"; if [[ "$cout" == *$'scripts/n.sh\tgitleaks\t2'* ]]; then r=0; else r=1; fi; check "--counts prints file, tool, hits" $r
# every allowlist row of the repo carries a count (so a new call in a listed file is caught), and it equals the real hit count
if awk -F'\t' '!/^#/ && NF { if ($4 !~ /^[0-9]+$/) { bad++; print "no count: " $1 " " $2 > "/dev/stderr" } } END { exit bad > 0 }' "$here/benchmarks/pinned-tool-allow.tsv" 2> "$T/nocount"; then r=0; else r=1; fi; check "every repo allowlist row has a count ($(head -c 200 "$T/nocount"))" $r
bash "$L" --counts 2>/dev/null | grep -v '^ok ' | LC_ALL=C sort > "$T/real-counts"; awk -F'\t' '!/^#/ && NF { print $1 "\t" $2 "\t" $4 "\t" $5 "\t" $6 }' "$here/benchmarks/pinned-tool-allow.tsv" | LC_ALL=C sort > "$T/row-counts"
if diff -q "$T/real-counts" "$T/row-counts" > /dev/null; then r=0; else r=1; fi; check "the repo's counts AND code-line caps equal a real run (a lower real count means the row can be tightened)" $r
# code-line cap (col 5): hits are classified by their PHYSICAL line (^\s*# = comment, else code); a comment mention can not pay for a real call
kmk() { mkroot; printf "$1" > "$T/r/scripts/k.sh"; printf 'scripts/k.sh\tgitleaks\tprose\t%s\t%s\t%s\n' "$2" "$3" "${4:-}" >> "$T/r/benchmarks/pinned-tool-allow.tsv"; }
kh() { bash "$L" --root "$T/r" --counts 2>/dev/null | awk -F'\t' '$1 == "scripts/k.sh" { print $5 }'; }   # the code hash --counts prints for scripts/k.sh (the re-pin step)
kmk '#!/bin/bash\n# gitleaks note\n# gitleaks again\n' 2 0; lint; if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "a comment-only file within its total cap and code cap 0 is clean (rc=$lrc: $lerr)" $r
kmk '#!/bin/bash\n# gitleaks note\ngitleaks detect\n' 2 0; lint; if [[ $lrc -eq 1 ]] && has "$lerr" "1 CODE-line hits, row excuses 0"; then r=0; else r=1; fi; check "swapping one comment mention for a real call (total still 2) is RED (rc=$lrc: $lerr)" $r
kmk '#!/bin/bash\n# gitleaks note\ngitleaks detect\n' 2 1; HD=$(kh); kmk '#!/bin/bash\n# gitleaks note\ngitleaks detect\n' 2 1 "$HD"; lint; if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "a code cap of 1 with its pinned code hash excuses the one code-line hit (rc=$lrc: $lerr)" $r
kmk '#!/bin/bash\n# gitleaks note\ngitleaks detect\n' 2 x; lint; if [[ $lrc -eq 2 ]] && has "$lerr" "code cap"; then r=0; else r=1; fi; check "a non-integer code cap is rc 2 (rc=$lrc: $lerr)" $r
kmk '#!/bin/bash\n# gitleaks note\ngitleaks detect\n' 2 0; mutof '/#M:codecap/s/-gt \${kcap\[\$k\]}/-gt 999999/' "$T/mut-nocodecap.sh"; bash "$T/mut-nocodecap.sh" --root "$T/r" > /dev/null 2>&1; if [[ $? -eq 0 ]]; then r=0; else r=1; fi; check "mutation: without the code-cap check the swapped file passes, so the swap case is RED against it" $r
kmk '#!/bin/bash\n# gitleaks note\ngitleaks detect\n' 2 1; cout="$(bash "$L" --root "$T/r" --counts 2>/dev/null)"; if [[ "$cout" == *$'scripts/k.sh\tgitleaks\t2\t1'* ]]; then r=0; else r=1; fi; check "--counts prints the code-line hits as a 4th column" $r
# code HASH (col 6): the count alone let a code call be swapped for another at the same count
kmk '#!/bin/bash\ngitleaks detect\n' 1 1; lint; if [[ $lrc -eq 1 ]] && has "$lerr" "code lines changed" && has "$lerr" "re-pin with --counts"; then r=0; else r=1; fi; check "a code cap > 0 with NO pinned hash is RED (rc=$lrc: $lerr)" $r
kmk '#!/bin/bash\ngitleaks detect\n' 1 1 "$(kh | head -c 11)x"; lint; if [[ $lrc -eq 2 ]] && has "$lerr" "not 12 hex"; then r=0; else r=1; fi; check "a malformed code hash is rc 2 (rc=$lrc: $lerr)" $r
kmk '#!/bin/bash\ngitleaks detect\nx=1\n' 1 1; HD=$(kh); kmk '#!/bin/bash\ngitleaks detect\nx=1\n' 1 1 "$HD"; lint; if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "baseline: the pinned hash of one code call is clean (rc=$lrc: $lerr)" $r
kmk '#!/bin/bash\ngitleaks protect\nx=1\n' 1 1 "$HD"; lint; if [[ $lrc -eq 1 ]] && has "$lerr" "code lines changed; re-pin with --counts after review"; then r=0; else r=1; fi; check "SWAP: one code call replaced by another at the SAME count is RED (rc=$lrc: $lerr)" $r
kmk '#!/bin/bash\ngitleaks detect --x\nx=1\n' 1 1 "$HD"; lint; if [[ $lrc -eq 1 ]] && has "$lerr" "code lines changed"; then r=0; else r=1; fi; check "any edit of a code line (an added flag) is RED (rc=$lrc: $lerr)" $r
kmk '#!/bin/bash\nx=1\n  gitleaks detect  \n' 1 1 "$HD"; lint; if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "a pure move of the line (and its indentation) keeps the hash (rc=$lrc: $lerr)" $r
kmk '#!/bin/bash\ngitleaks detect\ngitleaks protect\n' 2 2; H2=$(kh); kmk '#!/bin/bash\ngitleaks protect\nx=1\ngitleaks detect\n' 2 2 "$H2"; lint; if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "reordering two pinned code calls keeps the set hash (rc=$lrc: $lerr)" $r
kmk '#!/bin/bash\ngitleaks protect\nx=1\n' 1 1 "$HD"; mutof '/#M:hash/s/"\$(chash "\$k")" != "\${khash\[\$k\]:-}"/"a" != "a"/' "$T/mut-nohash.sh"; bash "$T/mut-nohash.sh" --root "$T/r" > /dev/null 2>&1; if [[ $? -eq 0 ]]; then r=0; else r=1; fi; check "mutation: with the hash comparison ignored the swapped call passes, so the SWAP case is RED against it" $r
# continuation group: the hash input is the WHOLE joined command, so an argument edit on a continuation line is RED and a pure move of the whole command is not
CG='#!/bin/bash\nx=1\ngitleaks detect \\\n  --config good.toml \\\n  --verbose\n'
kmk "$CG" 1 1; HG=$(kh); kmk "$CG" 1 1 "$HG"; lint; if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "baseline: a pinned multi-line command is clean (rc=$lrc: $lerr)" $r
kmk '#!/bin/bash\nx=1\ngitleaks detect \\\n  --config evil.toml \\\n  --verbose\n' 1 1 "$HG"; lint; if [[ $lrc -eq 1 ]] && has "$lerr" "code lines changed"; then r=0; else r=1; fi; check "CONTINUATION edit: an argument changed on a continuation line is RED (rc=$lrc: $lerr)" $r
kmk '#!/bin/bash\ny=2\nz=3\ngitleaks detect \\\n  --config good.toml \\\n  --verbose\nx=1\n' 1 1 "$HG"; lint; if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "a pure move of the whole multi-line command keeps the hash (rc=$lrc: $lerr)" $r
mutof '/#M:group/s/for (k = 2; k <= nl; k++) g = g " " trim(RAW\[k\])/;/' "$T/mut-group.sh"
kmk "$CG" 1 1; HM=$(bash "$T/mut-group.sh" --root "$T/r" --counts 2>/dev/null | awk -F'\t' '$1 == "scripts/k.sh" { print $5 }')   # the mutant's own pin of the GOOD command
kmk '#!/bin/bash\nx=1\ngitleaks detect \\\n  --config evil.toml \\\n  --verbose\n' 1 1 "$HM"; bash "$T/mut-group.sh" --root "$T/r" > /dev/null 2>&1; if [[ $? -eq 0 ]]; then r=0; else r=1; fi; check "mutation: hashing the physical line only lets a continuation-argument edit through (so the CONTINUATION case is RED against it)" $r
# <tool>.sh as the first word of a simple command is a call (blunt); as an argument or a data file name it is a file name
for b in 'gitleaks.sh arg' './gitleaks.sh' 'scripts/gitleaks.sh --x' 'a && gitleaks.sh' 'if gitleaks.sh; then :; fi'; do mkroot; printf '#!/bin/bash\n%s\n' "$b" > "$T/r/scripts/fz.sh"; lint
  if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/fz.sh:2 names gitleaks"; then r=0; else r=1; fi; check "<tool>.sh in command position is a call: $b (rc=$lrc: $lerr)" $r; done
for b in 'cat gitleaks.sh' 'bash scripts/gitleaks.sh' 'echo "see gitleaks.sh"'; do mkroot; printf '#!/bin/bash\n%s\n' "$b" > "$T/r/scripts/fw.sh"; lint
  if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "<tool>.sh as an argument stays a file name (known limit, a wrapper is invoked through bash): $b (rc=$lrc: $lerr)" $r; done
for b in 'x=gitleaks.detect' 'gitleaks.detect' 'gitleaks.shx detect'; do mkroot; printf '#!/bin/bash\n%s\n' "$b" > "$T/r/scripts/fx.sh"; lint
  if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/fx.sh:2 names gitleaks"; then r=0; else r=1; fi; check "<tool>.<non-file-suffix> is a finding, not a file name: $b (rc=$lrc: $lerr)" $r; done
for b in 'cat gitleaks.toml' 'cat x/gitleaks.json' 'tar -xf shellcheck.tar.xz'; do mkroot; printf '#!/bin/bash\n%s\n' "$b" > "$T/r/scripts/fy.sh"; lint
  if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "a real file suffix still reads as a file name: $b (rc=$lrc: $lerr)" $r; done
# EXPECTED-MISS: spellings the lint does NOT catch, by design (literal bare names only; the runtime guarantee is pinned-tool.sh's). One row each:
# if a future change catches one, this case FAILS: move the row into QFORMS/FORMS then.
XMISS=('gitlea[k]s detect' 'gitleak? detect' 'g${x}itleaks detect' '$a$b detect' 'p = "git" + "leaks"' '"$GL" detect' 'x=$(printf %s gitl eaks)' 'gitleaks.exe detect' 'g\itleaks detect' '$'"'"'\x67itleaks'"'"' detect')
# `$'\x67itleaks'` is ANSI-C quoting (bash expands \x67 to g): a quoting form, not a literal bare name, so it is indirection like g${x}itleaks; the runtime guarantee is pinned-tool.sh's.
for b in "${XMISS[@]}"; do mkroot; printf '#!/bin/bash\n%s\n' "$b" > "$T/r/scripts/x.sh"; lint
  if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "EXPECTED-MISS (indirection, out of scope; if this FAILS the lint now catches it: move the row to a RED table): $b" $r; done
# EXPECTED-MISS (branch-new): `gitleaks.tar.gz` in command position is an archive name, not a call (only `.sh` is counted there); a heredoc DATA line that starts with `#`
# is classified C (comment) though it is not shell, so it can pay for a code call against the code cap without moving the code hash (the text of a C line is not hashed).
for b in 'gitleaks.tar.gz' './gitleaks.tar.xz x'; do mkroot; printf '#!/bin/bash\n%s\n' "$b" > "$T/r/scripts/xt.sh"; lint
  if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "EXPECTED-MISS (an archive name in command position is not counted; if this FAILS the lint now catches it): $b" $r; done
mkroot; printf '#!/bin/bash\nbash <<EOF\n#gitleaks\nEOF\n' > "$T/r/scripts/xh.sh"; printf 'scripts/xh.sh\tgitleaks\tprose\t1\t0\n' >> "$T/r/benchmarks/pinned-tool-allow.tsv"; lint
if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "EXPECTED-MISS (a heredoc data line starting with # counts as a comment; if this FAILS the lint now classifies heredocs) (rc=$lrc: $lerr)" $r

# ---- fail-open closes (security review of 15876154): a comment's backslash, unreadable/deleted files, a failing awk, odd path names
gmk() { mkroot; git init -q "$T/r"; }
gadd() { git -C "$T/r" add -A > /dev/null 2>&1; }
mkroot; printf '#!/bin/bash\ntrue # note \\\ngitleaks detect\n' > "$T/r/scripts/cm.sh"; lint
if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/cm.sh:3"; then r=0; else r=1; fi; check "a trailing comment ending in a backslash is not a continuation: the next line is still scanned (rc=$lrc: $lerr)" $r
mkroot; printf '#!/bin/bash\nx=1 \\\n  && true # a \\\ngitleaks detect\n' > "$T/r/scripts/cm2.sh"; lint
if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/cm2.sh:4"; then r=0; else r=1; fi; check "a comment inside a real continuation ends it too (rc=$lrc: $lerr)" $r
mkroot; printf '#!/bin/bash\ntrue \\\n  && gitleaks detect\n' > "$T/r/scripts/cm3.sh"; lint
if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/cm3.sh:3"; then r=0; else r=1; fi; check "a real continuation is still joined (rc=$lrc: $lerr)" $r
# ---- review of d6e0bb4a: no shell comment/continuation modelling. Every physical line AND the joined logical line is scanned; a hit in either is a finding.
CSHAPES=('true #note\\\ngitleaks detect' 'true;# note\\\ngitleaks detect' 'true \\\n#note\\\ngitleaks detect' 'true #\\\n  gitleaks detect' 'true \\\n# note \\\ngitleaks detect')
ci=0; for b in "${CSHAPES[@]}"; do ci=$((ci+1)); mkroot; printf "#!/bin/bash\n$b\n" > "$T/r/scripts/cs$ci.sh"; lint
  if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/cs$ci.sh:"; then r=0; else r=1; fi; check "comment/continuation shape $ci is RED (rc=$lrc: $lerr)" $r; done
mkroot; printf '#!/bin/bash\ngitlea\\\nks detect\n' > "$T/r/scripts/sp.sh"; lint
if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/sp.sh:2 names gitleaks"; then r=0; else r=1; fi; check "a name split by backslash-newline is RED at the logical line start (rc=$lrc: $lerr)" $r
mkroot; printf '#!/bin/bash\ntrue \\\n  && gitleaks detect\n' > "$T/r/scripts/one.sh"; lint
if [[ $lrc -eq 1 ]] && [[ "$(grep -c 'names gitleaks' <<< "$lerr")" == 1 ]]; then r=0; else r=1; fi; check "a hit seen in both forms is reported once (rc=$lrc: $lerr)" $r
# ---- review of 839c2451: a name split by backslash-newline INSIDE a comment-led or comment-trailed continuation group escaped (the joined scan returned early on a leading # and stripped comments)
SPLITS=('# note \\\ngitlea\\\nks detect' 'true # note \\\ngitlea\\\nks detect'); si=0
for b in "${SPLITS[@]}"; do si=$((si+1)); mkroot; printf "#!/bin/bash\n$b\n" > "$T/r/scripts/sc$si.sh"; lint
  if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/sc$si.sh:3 names gitleaks"; then r=0; else r=1; fi; check "a comment-led/-trailed continuation hiding a split name is RED (shape $si) (rc=$lrc: $lerr)" $r; done
mutof '/#M:joinedscan/s|m = split(found(suf)|m = split((L[1] ~ /^[[:space:]]*#/ ? "" : found(suf))|' "$T/mut-earlyret.sh"
mp=0; for b in "${SPLITS[@]}"; do mkroot; printf "#!/bin/bash\n$b\n" > "$T/r/scripts/sc.sh"; bash "$T/mut-earlyret.sh" --root "$T/r" > /dev/null 2>&1; [[ $? -eq 1 ]] || mp=$((mp+1)); done
if [[ $mp -ge 1 ]]; then r=0; else r=1; fi; check "mutation: restoring the leading-# early return / comment stripping misses the split shapes ($mp of ${#SPLITS[@]} missed), so the cases above are RED against it" $r
# ---- review of 55032d90: stripping ` # ...` from a physical line let a QUOTED ` # ` hide a real call after it. NO comment stripping anywhere.
QHASH=('git commit -m "fix # 3" && gitleaks detect' 'echo "a # b"; gitleaks detect' "echo 'x # y' && shellcheck a.sh")
m="$(missin "$L" scripts/qh.sh "$SH" "${QHASH[@]}" 2> "$T/missed")"; if [[ "$m" == 0 ]]; then r=0; else r=1; fi; check "a quoted ' # ' does not hide a real call: all ${#QHASH[@]} shapes RED ($m missed: $(head -c 200 "$T/missed"))" $r
mutof '/#M:case/s|l = tolower(l)|l = tolower(l); sub(/[[:space:]]#[[:space:]].*$/, "", l)|' "$T/mut-strip.sh"
m="$(missin "$T/mut-strip.sh" scripts/qh.sh "$SH" "${QHASH[@]}" 2>/dev/null)"; if [[ "${m:-0}" -ge ${#QHASH[@]} ]]; then r=0; else r=1; fi; check "mutation: restoring comment stripping on physical lines misses all ${#QHASH[@]} quoted-# shapes (missed ${m:-?}), so the table is RED against it" $r
# The mutants must be VALID awk on every awk: a bare `0` statement is a syntax error in BSD awk (rc 2, which the `-ne 1` / `-eq 1` tests below read as "caught" or "missed" by accident) and a silent no-op in gawk/mawk (rc 1, the CI result).
# nophys: a comment-modelling lint (a continuation group holding a # is skipped in BOTH forms): the shapes that hide a call behind a comment/continuation must go unseen.
mutof '/#M:phys/s|phys(FNR, l)|hs = (l ~ /#/) + (cont ? hs : 0); phys(FNR, hs ? "" : l)|' "$T/mut-nophys0.sh"
sed '/#M:joinedscan/s|found(suf)|(hs ? "" : found(suf))|' "$T/mut-nophys0.sh" > "$T/mut-nophys.sh"
mutof '/#M:joined/s/joined()/nr += 0/' "$T/mut-nojoin.sh"
mp=0; for b in "${CSHAPES[@]}"; do mkroot; printf "#!/bin/bash\n$b\n" > "$T/r/scripts/cs.sh"; bash "$T/mut-nophys.sh" --root "$T/r" > /dev/null 2>&1; [[ $? -eq 1 ]] || mp=$((mp+1)); done
if [[ $mp -ge 1 ]]; then r=0; else r=1; fi; check "mutation: modelling comments (a continuation group holding a # skipped) misses comment shapes ($mp of ${#CSHAPES[@]} missed), so the table is RED against it" $r
mkroot; printf '#!/bin/bash\ngitlea\\\nks detect\n' > "$T/r/scripts/sp.sh"; bash "$T/mut-nojoin.sh" --root "$T/r" > /dev/null 2>&1
if [[ $? -eq 1 ]]; then r=1; else r=0; fi; check "mutation: scanning only physical lines misses the split name (rc 0), so the split case above is RED against it" $r
if [[ "$(id -u)" == 0 ]]; then echo "note: root reads everything; unreadable-file cases pass vacuously" >&2; fi
mkroot; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/ur.sh"; chmod 000 "$T/r/scripts/ur.sh"; lint; chmod 600 "$T/r/scripts/ur.sh"
if [[ $lrc -eq 2 && "$(id -u)" != 0 ]] || [[ "$(id -u)" == 0 ]]; then r=0; else r=1; fi; check "an unreadable named file is rc 2, not a silent skip (rc=$lrc: $lerr)" $r
mkroot; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/noext"; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/ok.sh"; chmod 000 "$T/r/scripts/noext"; lint; chmod 600 "$T/r/scripts/noext"
if [[ $lrc -eq 2 && "$(id -u)" != 0 ]] || [[ "$(id -u)" == 0 ]]; then r=0; else r=1; fi; check "an unreadable shebang candidate is rc 2 (rc=$lrc: $lerr)" $r
mutof '/#M:read/s/exit 2/continue/' "$T/mut-read.sh"
mkroot; printf '#!/bin/bash\ngitleaks detect\n' > "$T/r/scripts/ur.sh"; chmod 000 "$T/r/scripts/ur.sh"; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/ok.sh"; bash "$T/mut-read.sh" --root "$T/r" > /dev/null 2>&1; mrc=$?; chmod 600 "$T/r/scripts/ur.sh"
if [[ $mrc -ne 2 || "$(id -u)" == 0 ]]; then r=0; else r=1; fi; check "mutation: without the readable check an unreadable file is skipped silently (rc=$mrc), so the unreadable cases are RED against it" $r
gmk; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/gone.sh"; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/ok.sh"; gadd; rm "$T/r/scripts/gone.sh"; lint
if [[ $lrc -eq 0 ]] && has "$lerr" "1 listed path"; then r=0; else r=1; fi; check "a tracked file deleted from the worktree is skipped explicitly and counted (rc=$lrc: $lerr)" $r
# a failing awk is rc 2: a fake awk that does the real work and then exits 2, or exits 0 having silently dropped a file; per pass (scan: program has found; shebang: nextfile)
RAWK="$(command -v awk)"; mkdir -p "$T/badawk"
awkcase() { # <mode: fail|silent> <pass-marker: found|nextfile> <dir>
  mkdir -p "$3"; if [[ "$1" == fail ]]; then act="\"$RAWK\" \"\$@\"; exit 2"; else act="\"$RAWK\" \"\$@\" | grep -v -e a.sh -e noext; exit 0"; fi
  printf '#!/bin/sh\ncase "$*" in *%s*) %s ;; esac\nexec "%s" "$@"\n' "$2" "$act" "$RAWK" > "$3/awk"; chmod +x "$3/awk"; }
mkawkroot() { mkroot; printf '#!/bin/bash\ngitleaks detect\n' > "$T/r/scripts/a.sh"; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/noext"; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/b.sh"; }
for m in fail silent; do for pm in found nextfile; do awkcase $m $pm "$T/badawk/$m-$pm"; mkawkroot
  PATH="$T/badawk/$m-$pm:$PATH" bash "$L" --root "$T/r" > /dev/null 2> "$T/lerr"; lrc=$?
  if [[ $lrc -eq 2 ]]; then r=0; else r=1; fi; check "awk $m in the $pm pass is rc 2, never a quiet pass (rc=$lrc: $(head -c 200 "$T/lerr"))" $r; done; done
mutof '/#M:rc/s/|| { echo.*$/|| true/' "$T/mut-rc.sh"; mutof '/#M:cnt/s/^\[\[ \$scanned -eq \$nfiles \]\] || {.*$/true/' "$T/mut-cnt.sh"
mutof '/#M:sbrc/s/|| { echo.*$//' "$T/mut-sbrc.sh"; mutof '/#M:sbcnt/s/^  \[\[ "\$nread" == "\$nrest" \]\] || {.*$/  true/' "$T/mut-sbcnt.sh"
mkawkroot; awkcase fail found "$T/badawk/m1"; PATH="$T/badawk/m1:$PATH" bash "$T/mut-rc.sh" --root "$T/r" > /dev/null 2>&1; mrc=$?
if [[ $mrc -ne 2 ]]; then r=0; else r=1; fi; check "mutation: ignoring the scan pass status lets a failing awk through (rc=$mrc)" $r
mkawkroot; awkcase silent found "$T/badawk/m2"; PATH="$T/badawk/m2:$PATH" bash "$T/mut-cnt.sh" --root "$T/r" > /dev/null 2>&1; mrc=$?
if [[ $mrc -ne 2 ]]; then r=0; else r=1; fi; check "mutation: without the read count a silent awk passes (rc=$mrc)" $r
mkawkroot; awkcase fail nextfile "$T/badawk/m3"; PATH="$T/badawk/m3:$PATH" bash "$T/mut-sbrc.sh" --root "$T/r" > /dev/null 2>&1; mrc=$?
if [[ $mrc -ne 2 ]]; then r=0; else r=1; fi; check "mutation: ignoring the shebang pass status lets a failing awk through (rc=$mrc)" $r
mkawkroot; awkcase silent nextfile "$T/badawk/m4"; PATH="$T/badawk/m4:$PATH" bash "$T/mut-sbcnt.sh" --root "$T/r" > /dev/null 2>&1; mrc=$?
if [[ $mrc -ne 2 ]]; then r=0; else r=1; fi; check "mutation: without the shebang read count a silent awk passes (rc=$mrc)" $r
# path encoding: git quotes odd names unless -z is used end to end
gmk; printf '#!/bin/bash\ngitleaks detect\n' > "$T/r/scripts/é x.sh"; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/ok.sh"; gadd; lint
if [[ $lrc -eq 1 ]] && has "$lerr" "é x.sh:2"; then r=0; else r=1; fi; check "a non-ASCII name with a space is scanned (core.quotePath cannot hide it) (rc=$lrc: $lerr)" $r
gmk; printf '#!/bin/bash\ngitleaks detect\n' > "$T/r/x=1.sh"; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/ok.sh"; gadd; lint
if [[ $lrc -eq 1 ]] && has "$lerr" "x=1.sh:2"; then r=0; else r=1; fi; check "a name that looks like an awk assignment operand is still read as a file (rc=$lrc: $lerr)" $r
gmk; printf '#!/bin/bash\ngitleaks detect\n' > "$T/r/scripts/é"; chmod +x "$T/r/scripts/é"; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/ok.sh"; gadd; lint
if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/é:2"; then r=0; else r=1; fi; check "a non-ASCII extensionless shebang file is found (rc=$lrc: $lerr)" $r
gmk; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/ok.sh"; : > "$T/r/scripts/a"$'\n'"b.sh"; gadd; lint
if [[ $lrc -eq 2 ]] && has "$lerr" "newline or a tab"; then r=0; else r=1; fi; check "a name with a newline is rc 2 (rc=$lrc: $lerr)" $r
gmk; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/ok.sh"; : > "$T/r/scripts/a"$'\t'"b.sh"; gadd; lint
if [[ $lrc -eq 2 ]] && has "$lerr" "newline or a tab"; then r=0; else r=1; fi; check "a name with a tab is rc 2 (rc=$lrc: $lerr)" $r
mkroot; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/ok.sh"; : > "$T/r/scripts/a"$'\n'"b.sh"; lint
if [[ $lrc -eq 2 ]]; then r=0; else r=1; fi; check "a name with a newline is rc 2 in a plain (non-git) tree too (rc=$lrc: $lerr)" $r
# ---- the helper: no pin row is exit 2 and an empty pin can never match; a relative PATH entry is refused
mkdir -p "$T/rt/scripts" "$T/rt/benchmarks"; cp "$H" "$T/rt/scripts/pinned-tool.sh"
fake "$T/silent" gitleaks ""; printf '#!/bin/sh\nexit 0\n' > "$T/silent/gitleaks"; chmod +x "$T/silent/gitleaks"   # prints no version at all
grep -v '^gitleaks' "$here/benchmarks/tool-pins.tsv" > "$T/rt/benchmarks/tool-pins.tsv"
env -i HOME="$T" PATH="$T/silent:$SYS" bash "$T/rt/scripts/pinned-tool.sh" gitleaks > "$T/out" 2> "$T/err"; rc=$?
if [[ $rc -eq 2 && -z "$(cat "$T/out")" ]] && has "$(cat "$T/err")" "no (or a malformed) gitleaks row"; then r=0; else r=1; fi; check "no pin row for the tool -> rc 2 and nothing printed, even with a binary that prints no version (rc=$rc)" $r
printf 'gitleaks\t\t2026-12-14\tx\t1\tx\t\t\n' >> "$T/rt/benchmarks/tool-pins.tsv"
env -i HOME="$T" PATH="$T/silent:$SYS" bash "$T/rt/scripts/pinned-tool.sh" gitleaks > "$T/out" 2> "$T/err"; rc=$?
if [[ $rc -eq 2 && -z "$(cat "$T/out")" ]]; then r=0; else r=1; fi; check "an EMPTY pin value is rc 2 too: a binary printing no version never matches it (rc=$rc)" $r
# mutation: guard replaced by `true ||` and the empty-match check removed -> a silent binary would be accepted (proves the two guards are load-bearing)
sed 's/^\[\[ "\$want" =~ [^|]*||/true ||/; s/-n "\$got" && -n "\$want" && //' "$T/rt/scripts/pinned-tool.sh" > "$T/rt/scripts/mut.sh"
env -i HOME="$T" PATH="$T/silent:$SYS" bash "$T/rt/scripts/mut.sh" gitleaks > "$T/out" 2> /dev/null; rc=$?
if [[ $rc -eq 0 && -n "$(cat "$T/out")" ]]; then r=0; else r=1; fi; check "mutation: without the guards a silent binary IS accepted (fail-open), so the two cases above are RED against it (rc=$rc)" $r
mkdir -p "$T/cwd"; fake "$T/cwd" gitleaks "$(pin gitleaks)"
for rel in . "" "./"; do
  (cd "$T/cwd" && env -i HOME="$T" PATH="$rel:$SYS" bash "$H" gitleaks > "$T/out" 2> "$T/err"); rc=$?
  if [[ $rc -eq 3 && -z "$(cat "$T/out")" ]]; then r=0; else r=1; fi; check "a relative PATH entry '$rel' is never a candidate: the cwd binary is not returned (rc=$rc)" $r
done
rm -rf "$T/r"; mkdir -p "$T/r/benchmarks"; printf '# allow\n' > "$T/r/benchmarks/pinned-tool-allow.tsv"; lint
if [[ $lrc -eq 2 ]]; then r=0; else r=1; fi; check "no file scanned is rc 2 (a check of nothing)" $r
if bash "$L" > "$T/lout" 2> "$T/lerr"; lrc=$?; [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "the repo: 0 unexplained bare calls (rc=$lrc: $(head -c 300 "$T/lerr"))" $r

# the hashing pass is a python3 child: its failure is rc 2, never "code lines changed" (a status behind a process substitution never reaches an `||`)
RPY="$(command -v python3)"; mkdir -p "$T/pystub"
pystub() { printf '#!/bin/bash\n%s\n' "$1" > "$T/pystub/python3"; chmod +x "$T/pystub/python3"; }
k2mk() { kmk '#!/bin/bash\ngitleaks detect\nx=1\n' 1 1; HD=$(kh); kmk '#!/bin/bash\ngitleaks detect\nx=1\n' 1 1 "$HD"; printf '#!/bin/bash\ngitleaks protect\n' > "$T/r/scripts/k2.sh"; printf 'scripts/k2.sh\tgitleaks\tprose\t1\t1\t%s\n' "aaaaaaaaaaaa" >> "$T/r/benchmarks/pinned-tool-allow.tsv"; }
kmk '#!/bin/bash\ngitleaks detect\nx=1\n' 1 1 "$HD"; pystub 'exit 1'; PATH="$T/pystub:$PATH" bash "$L" --root "$T/r" > /dev/null 2> "$T/lerr"; lrc=$?; lerr="$(cat "$T/lerr")"
if [[ $lrc -eq 2 ]] && has "$lerr" "the hashing pass failed"; then r=0; else r=1; fi; check "a python3 that exits 1 is rc 2 with the hashing message (rc=$lrc: $lerr)" $r
pystub 'exit 0'; PATH="$T/pystub:$PATH" bash "$L" --root "$T/r" > /dev/null 2> "$T/lerr"; lrc=$?; lerr="$(cat "$T/lerr")"
if [[ $lrc -eq 2 ]] && has "$lerr" "the hashing pass failed"; then r=0; else r=1; fi; check "a python3 that prints nothing is rc 2, not 'code lines changed' (rc=$lrc: $lerr)" $r
k2mk; pystub "$RPY \"\$@\" | head -n 1"; PATH="$T/pystub:$PATH" bash "$L" --root "$T/r" > /dev/null 2> "$T/lerr"; lrc=$?; lerr="$(cat "$T/lerr")"
if [[ $lrc -eq 2 ]] && has "$lerr" "produced 1 of 2 row hashes"; then r=0; else r=1; fi; check "a python3 that prints a truncated set (1 of 2 rows) is rc 2 (rc=$lrc: $lerr)" $r
mutof '/#M:hashrc/s/|| { echo.*$//' "$T/mut-hrc.sh"; mutof '/#M:hashcnt/s/^  \[\[ "\$got" == "\$want" \]\] || {.*$/  true/' "$T/mut-hcnt.sh"
kmk '#!/bin/bash\ngitleaks detect\nx=1\n' 1 1 "$HD"; pystub "$RPY \"\$@\"; exit 1"; PATH="$T/pystub:$PATH" bash "$L" --root "$T/r" > /dev/null 2> "$T/lerr"; lrc=$?
if [[ $lrc -eq 2 ]]; then r=0; else r=1; fi; check "a python3 that prints the full set but exits 1 is rc 2 (rc=$lrc)" $r
PATH="$T/pystub:$PATH" bash "$T/mut-hrc.sh" --root "$T/r" > /dev/null 2>&1; mrc=$?
if [[ $mrc -ne 2 ]]; then r=0; else r=1; fi; check "mutation: without the hasher status check a failing python3 is not rc 2 (rc=$mrc)" $r
k2mk; pystub "$RPY \"\$@\" | head -n 1"; PATH="$T/pystub:$PATH" bash "$T/mut-hcnt.sh" --root "$T/r" > /dev/null 2>&1; mrc=$?
if [[ $mrc -ne 2 ]]; then r=0; else r=1; fi; check "mutation: without the row-count check a truncated hash set is not rc 2 (rc=$mrc)" $r

if grep -Eq 'illegal byte count|invalid number|illegal option|invalid option' "$T/selferr"; then r=1; else r=0; fi; check "the selftest's own stderr has no illegal byte count / invalid number / option errors from a quietly failing tool ($(head -n 3 "$T/selferr" | tr '\n' ' '))" $r
if [[ $bad -ne 0 ]]; then echo "pinned-tool-lint-selftest: $bad of $n FAILED" >&2; exit 1; fi
echo "ok pinned-tool-lint-selftest: $n cases"
