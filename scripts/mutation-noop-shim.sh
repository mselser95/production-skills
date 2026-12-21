#!/usr/bin/env bash
# mutation-noop-shim.sh -- run ONE selftest with a PATH shim `sed` that finds no-op mutants a static checker cannot see.
# A selftest "mutates" a fixture with `sed -i`; if the expression matched nothing, the mutant is byte-identical to the control and the case
# proves nothing (it passes whether or not the guarded check works). Most selftests build the expression at run time, so only a run sees it.
# The shim delegates to the REAL sed, and for every in-place edit hashes each file argument before and after. An edit that left a file
# byte-identical is logged (expression + caller). Each shim process writes its OWN log file (no shared appended file: concurrent
# writers truncate). Usage: mutation-noop-shim.sh <selftest.sh> [args...]
# Exit: 1 a no-op mutant was found | 2 the selftest itself failed (no no-op) | 0 clean. Prints "in-place edits seen: N, no-ops: M".
# Limit: only a `sed` resolved through PATH is seen (an absolute /usr/bin/sed or `env -i` call escapes; "seen: 0" says so).
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
[[ $# -ge 1 ]] || { echo "usage: $0 <selftest.sh> [args...]" >&2; exit 64; }
W="$(mktemp -d "${TMPDIR:-/tmp}/noopshim.XXXXXX")"; trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/log"
real=$(command -v sed) || { echo "no sed on PATH" >&2; exit 64; }
cat >"$W/bin/sed" <<SHIM
#!/usr/bin/env bash
real='$real'; log='$W/log'
inplace=0
for a in "\$@"; do
  case "\$a" in --) break ;; --in-place*|-i*|-[EnrsuzBl]*i*) [[ \$a == -[!-]* || \$a == --in-place* ]] && inplace=1 ;; esac
done
if [[ \$inplace -eq 0 ]]; then exec "\$real" "\$@"; fi
h() { if command -v sha256sum >/dev/null 2>&1; then sha256sum <"\$1"; else shasum -a 256 <"\$1"; fi; }
files=() before=()
for a in "\$@"; do [[ -f \$a ]] && { files+=("\$a"); before+=("\$(h "\$a")"); }; done
"\$real" "\$@"; rc=\$?
me="\$log/p\$\$.\$RANDOM"
caller=\$(ps -o args= -p "\$PPID" 2>/dev/null | tr '\t\n' '  ' | cut -c1-160)
expr=\$(printf '%s ' "\$@" | tr '\t\n' '  ')
for i in "\${!files[@]}"; do
  after=\$(h "\${files[\$i]}" 2>/dev/null)
  if [ "\${before[\$i]}" = "\$after" ]; then printf 'N\t%s\t%s\tcaller: %s\n' "\${files[\$i]##*/}" "\$expr" "\$caller" >>"\$me"
  else printf 'E\t%s\n' "\${files[\$i]##*/}" >>"\$me"; fi
done
exit \$rc
SHIM
chmod +x "$W/bin/sed"
PATH="$W/bin:$PATH" bash "$@"; src=$?
seen=0 noop=0
shopt -s nullglob
for f in "$W"/log/p*; do
  while IFS=$'\t' read -r k a b c; do
    seen=$((seen+1))
    if [[ $k == N ]]; then noop=$((noop+1)); echo "NOOP mutant: file=$a args=[$b] $c"; fi
  done <"$f"
done
echo "mutation-noop-shim: in-place edits seen: $seen, no-ops: $noop (selftest rc=$src)"
[[ $noop -gt 0 ]] && exit 1
[[ $src -ne 0 ]] && exit 2
exit 0
