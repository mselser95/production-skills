#!/usr/bin/env bash
# prepush-hygiene.sh FILE... -- GREPQ-UNDER-PIPEFAIL, portably. In a file with `set ... pipefail`, a line `cmd | grep -q p` (grep exits at the first match, the
# writer takes SIGPIPE, pipefail turns the MATCH into a failure, nondeterministically) is a finding. This is the rule that failed CI on the pre-push guard
# itself (2026-12-12). gate-hygiene-fitness.sh has it too (its scan was blind on macOS until it moved to `grep --null`, 2026-12-12); this awk runs over every changed file, not only the gate's directories, and needs no GNU tool. Fix: `[[ -n "$(cmd | grep p || true)" ]]`
# or match a captured variable. Exit 0 clean, 1 a finding, 2 usage. Comment lines are skipped and quoted text is stripped first, as gate-hygiene does; exempt a
# real exception with `# hygiene-ok: GREPQ-UNDER-PIPEFAIL <reason>` on the line before.
set -uo pipefail
# FILE... --ratchet (the flag LAST, so the reproduce line still starts `bash scripts/prepush-hygiene.sh FILE`): the same scan, minus the hits benchmarks/gate-hygiene-ratchet.tsv holds (file, rule, hash of the trimmed line), as gate-hygiene judges them.
# The file list arrives as ARGUMENTS, never spliced into a command string (a name holding `&`, `$(...)` or a quote must stay data).
if (( $# > 1 )) && [[ "${!#}" == "--ratchet" ]]; then
  set -- "${@:1:$#-1}"
  bad=0
  while IFS= read -r l; do
    [[ -n "$l" ]] || continue
    f=${l%%:*}; t=${l#*: GREPQ-UNDER-PIPEFAIL: }; t=${t#"${t%%[![:space:]]*}"}
    h=$(printf '%s\n' "$t" | git hash-object --stdin | cut -c1-12)
    r=$(awk -F"\t" -v f="$f" -v h="$h" '$1==f && $2=="GREPQ-UNDER-PIPEFAIL" && $3==h {print 1; exit}' benchmarks/gate-hygiene-ratchet.tsv 2>/dev/null || true)
    [[ -n "$r" ]] && continue
    echo "$l"; bad=1
  done < <(bash "$0" "$@" 2>/dev/null)   # no --ratchet in the child: the plain scan
  exit "$bad"
fi
(( $# > 0 )) || { echo "usage: prepush-hygiene.sh FILE..." >&2; exit 2; }
rc=0
for f in "$@"; do
  [[ -f "$f" ]] || continue
  awk -v f="$f" '
    /^[[:space:]]*set[[:space:]].*pipefail/ { pf = 1 }
    { lines[NR] = $0 }
    END {
      if (!pf) exit 0
      for (i = 1; i <= NR; i++) {
        l = lines[i]
        if (l ~ /^[[:space:]]*#/) continue
        if (i > 1 && lines[i-1] ~ /hygiene-ok: GREPQ-UNDER-PIPEFAIL/) continue
        gsub(/\$\047([^\047\\]|\\.)*\047/, "", l)  # ANSI-C quoted strings carry backslash-quote escapes
        gsub(/\047[^\047]*\047/, "", l); gsub(/"[^"]*"/, "", l)
        if (l ~ /(^|[^|])\|[[:space:]]*grep[[:space:]]+(-[a-zA-Z]*[[:space:]]+)*-[a-zA-Z]*q/) { printf "%s:%d: GREPQ-UNDER-PIPEFAIL: %s\n", f, i, lines[i]; bad = 1 }
      }
      exit bad
    }' "$f" || rc=1
done
(( rc == 0 )) || echo "prepush-hygiene: grep -q at the end of a pipeline under pipefail: capture the output ([[ -n \"\$(... || true)\" ]]) instead" >&2
exit "$rc"
