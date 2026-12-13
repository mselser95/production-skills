#!/usr/bin/env bash
# crud-checkfast-parity.sh [<prod-new dir>] -- every `$(MAKE) <target>` in prod-new/template's check-fast must also be in
# prod-new/template-crud's check-fast, unless prod-new/crud-checkfast-exclusions.tsv has a row `target<TAB>reason` for it.
# A crud-generated repo must not lose a guarantee the events one has. Exit 0 parity; 1 a FAIL line; 2 cannot run.
set -uo pipefail
pn="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
ex="$pn/crud-checkfast-exclusions.tsv"
for f in "$pn/template/Makefile" "$pn/template-crud/Makefile" "$ex"; do [ -f "$f" ] || { echo "crud-parity: cannot read $f"; exit 2; }; done
targets() { # check-fast recipe lines: $(MAKE) [--flags] <target>
  awk '/^check-fast:/{on=1;next} on&&/^[^\t#]/{on=0} on&&/\$\(MAKE\)/{
    for(i=1;i<=NF;i++) if($i=="$(MAKE)"){j=i+1; while($j ~ /^-/)j++; print $j; break}}' "$1" | sort -u
}
ev=$(targets "$pn/template/Makefile"); cr=$(targets "$pn/template-crud/Makefile")
[ -n "$ev" ] && [ -n "$cr" ] || { echo "crud-parity: FAIL no check-fast targets parsed (events=$(echo "$ev"|wc -w) crud=$(echo "$cr"|wc -w))"; exit 1; }
rc=0
while IFS= read -r t; do
  echo "$cr" | grep -qx -- "$t" && continue
  if grep -v '^#' "$ex" | awk -F'\t' -v t="$t" '$1==t && length($2)>0{f=1} END{exit !f}'; then continue; fi
  echo "crud-parity: FAIL '$t' is in the events check-fast, absent from crud's, and has no exclusion row with a reason"; rc=1
done <<<"$ev"
while IFS=$'\t' read -r t reason; do
  case "$t" in '' | '#'*) continue ;; esac
  [ -n "$reason" ] || { echo "crud-parity: FAIL exclusion '$t' has no reason"; rc=1; }
  echo "$ev" | grep -qx -- "$t" || { echo "crud-parity: FAIL exclusion '$t' is not in the events check-fast (stale row)"; rc=1; }
  ! echo "$cr" | grep -qx -- "$t" || { echo "crud-parity: FAIL exclusion '$t' is excluded but crud's check-fast runs it"; rc=1; }
done <"$ex"
[ "$rc" = 0 ] && echo "crud-parity: ok ($(echo "$ev" | wc -w | tr -d ' ') events targets covered)"
exit $rc
