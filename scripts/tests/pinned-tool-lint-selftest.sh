#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-30; pinning: false
# pinned-tool-lint-selftest.sh -- scripts/pinned-tool.sh (resolve the PINNED scanner/linter or fail loudly) and scripts/pinned-tool-lint.sh
# (a bare-name call of a pinned tool is RED). Cases: a fake tool of the WRONG version on PATH is a loud failure (rc 2, the pin and the found
# version named, never printed as a path); none at all is rc 3; the right one is found even behind a wrong one; an explicit override at the wrong
# version fails; a planted bare call is RED in several spellings; comments, echo text and an explained allowlist row are clean; a reason-less row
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
if [[ $lrc -eq 1 ]] && has "$lerr" "scripts/a.sh:2 calls gitleaks"; then r=0; else r=1; fi; check "planted \`command -v gitleaks\` -> RED naming file:line" $r
for body in 'gitleaks detect --source .' 'x=$(actionlint -version)' 'cat f | shellcheck -' 'if shellcheck a.sh; then :; fi' 'have actionlint || exit 2' 'timeout 5 gitleaks version' ; do
  mkroot; printf '#!/bin/bash\n%s\n' "$body" > "$T/r/scripts/b.sh"; lint
  if [[ $lrc -eq 1 ]]; then r=0; else r=1; fi; check "planted bare call is RED: $body" $r
done
mkroot; printf 'all:\n\t@actionlint\n' > "$T/r/Makefile"; lint; if [[ $lrc -eq 1 ]] && has "$lerr" "Makefile:2 calls actionlint"; then r=0; else r=1; fi; check "a Makefile bare call is RED" $r
mkroot; printf 'import subprocess\nsubprocess.run(["x"])\nos.system("shellcheck a.sh")\n' > "$T/r/scripts/c.py"; lint
if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "known limit, stated: a tool name inside a python string is not a command-position hit (rc 0)" $r
mkroot; printf '#!/bin/bash\n# gitleaks detect is the old way\necho "gitleaks not found"\nGL="$(bash scripts/pinned-tool.sh gitleaks)"\n"$GL" detect\n' > "$T/r/scripts/d.sh"; lint
if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "comments, echo text and the helper call are clean (rc=$lrc: $lerr)" $r
mkroot; printf '#!/bin/bash\ngitleaks version\n' > "$T/r/scripts/e.sh"; printf 'scripts/e.sh\tgitleaks\tdiagnostic only, never lints with it\n' >> "$T/r/benchmarks/pinned-tool-allow.tsv"; lint
if [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "an explained allowlist row makes the call clean" $r
mkroot; printf '#!/bin/bash\ngitleaks version\n' > "$T/r/scripts/e.sh"; printf 'scripts/e.sh\tgitleaks\t\n' >> "$T/r/benchmarks/pinned-tool-allow.tsv"; lint
if [[ $lrc -eq 2 ]]; then r=0; else r=1; fi; check "an allowlist row without a reason is rc 2" $r
mkroot; printf '#!/bin/bash\ntrue\n' > "$T/r/scripts/f.sh"; printf 'scripts/f.sh\tgitleaks\tnothing calls it any more\n' >> "$T/r/benchmarks/pinned-tool-allow.tsv"; lint
if [[ $lrc -eq 1 ]] && has "$lerr" "stale allowlist row"; then r=0; else r=1; fi; check "a stale allowlist row is RED" $r
mkroot; printf '#!/bin/bash\nshellcheck x.sh\n' > "$T/r/scripts/g.sh"; printf 'scripts/g.sh\tgitleaks\twrong tool for this file\n' >> "$T/r/benchmarks/pinned-tool-allow.tsv"; lint
if [[ $lrc -eq 1 ]]; then r=0; else r=1; fi; check "an allowlist row for another tool does not excuse the call" $r
rm -rf "$T/r"; mkdir -p "$T/r/benchmarks"; printf '# allow\n' > "$T/r/benchmarks/pinned-tool-allow.tsv"; lint
if [[ $lrc -eq 2 ]]; then r=0; else r=1; fi; check "no file scanned is rc 2 (a check of nothing)" $r
if bash "$L" > "$T/lout" 2> "$T/lerr"; lrc=$?; [[ $lrc -eq 0 ]]; then r=0; else r=1; fi; check "the repo: 0 unexplained bare calls (rc=$lrc: $(head -c 300 "$T/lerr"))" $r

if [[ $bad -ne 0 ]]; then echo "pinned-tool-lint-selftest: $bad of $n FAILED" >&2; exit 1; fi
echo "ok pinned-tool-lint-selftest: $n cases"
