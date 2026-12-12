#!/usr/bin/env bash
# prepush-hygiene.sh FILE... -- GREPQ-UNDER-PIPEFAIL, portably. In a file with `set ... pipefail`, a line `cmd | grep -q p` (grep exits at the first match, the
# writer takes SIGPIPE, pipefail turns the MATCH into a failure, nondeterministically) is a finding. This is the rule that failed CI on the pre-push guard
# itself (2026-12-12). gate-hygiene-fitness.sh has it too (its scan was blind on macOS until it moved to `grep --null`, 2026-12-12); this awk runs over every changed file, not only the gate's directories, and needs no GNU tool. Fix: `[[ -n "$(cmd | grep p || true)" ]]`
# or match a captured variable. Exit 0 clean, 1 a finding, 2 usage. Comment lines are skipped and quoted text is stripped first, as gate-hygiene does; exempt a
# real exception with `# hygiene-ok: GREPQ-UNDER-PIPEFAIL <reason>` on the line before.
set -uo pipefail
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
