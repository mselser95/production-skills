#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-30; pinning: false
# pinned-tool-lint-selftest.sh -- scripts/pinned-tool.sh (resolve the PINNED scanner/linter or fail loudly) and scripts/pinned-tool-lint.sh
# (a bare-name call of a pinned tool is RED). Cases: a fake tool of the WRONG version on PATH is a loud failure (rc 2, the pin and the found
# version named, never printed as a path); none at all is rc 3; the right one is found even behind a wrong one; an explicit override at the wrong
# version fails; a planted bare call is RED in 20 spellings, and the previous command-position regex (a mutant) misses most of them; comments, the helper call and an explained allowlist row are clean; a reason-less row
# is rc 2; a stale row is RED; the repo itself is 0 unexplained. No network, no real scanner needed.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
H="$here/scripts/pinned-tool.sh"; L="$here/scripts/pinned-tool-lint.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/ptl.XXXXXX")"; trap 'rm -rf "$T"' EXIT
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
  res "$SYS" "$tool"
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
mkroot; printf '#!/bin/bash\n# gitleaks detect is the old way\nGL="$(bash scripts/pinned-tool.sh gitleaks)"\nX=$(bash "$here/scripts/pinned-tool.sh" shellcheck)\n"$GL" detect\nf=.gitleaks.toml; g=gitleaks.toml; h=scripts/tests/gitleaks-selftest.sh\n' > "$T/r/scripts/d.sh"; lint
if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "comments, the helper call and dotted/dashed file names are clean (rc=$lrc: $lerr)" $r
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
awk '/^RX=/ { print "PRE=\"(^[0-9]+:|[;&|(`{!@]|\\\\$\\\\(|(^[0-9]+:|[[:space:]])(if|elif|while|until|then|do|else|exec|have|which|time|env)|command -v|type -[a-zA-Z]+|timeout [0-9]+)[[:space:]]*\""; print "RX=\"${PRE}(${TOOLS})([[:space:]]|\\\\)|;|\\\"|\\$)\""; next } { print }' "$L" > "$T/mut-lint.sh"
mm="$(formsmiss "$T/mut-lint.sh" 2>/dev/null)"; if [[ "${mm:-0}" -ge 10 ]]; then r=0; else r=1; fi; check "mutation: the old command-position regex misses >= 10 of the spellings (missed ${mm:-?}), so the table is RED against it" $r
# the sanctioned form is clean, even next to quotes/paths
mkroot; printf '#!/bin/bash\nGL="$(bash "$here/scripts/pinned-tool.sh" gitleaks)"; "$GL" detect\n' > "$T/r/scripts/g.sh"; lint
if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "the pinned-tool.sh argument is clean even quoted (rc=$lrc: $lerr)" $r
mkroot; printf '#!/bin/bash\nbash scripts/pinned-tool.sh gitleaks; gitleaks detect\n' > "$T/r/scripts/g.sh"; lint
if [[ $lrc -eq 1 ]]; then r=0; else r=1; fi; check "a bare call on the same line as a pinned-tool.sh call is still RED" $r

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

if [[ $bad -ne 0 ]]; then echo "pinned-tool-lint-selftest: $bad of $n FAILED" >&2; exit 1; fi
echo "ok pinned-tool-lint-selftest: $n cases"
