#!/usr/bin/env bash
# host-vocabulary.sh — core text uses the NEUTRAL term, never a Claude Code (or other
# host) name, unless an allowlist entry exempts that term in its context.
#
# SOURCE OF TRUTH. _shared/hosts.md: the "## Vocabulary" table (Claude Code column) and the
# ```vocab-allowlist block under it.
#
# TERMS. DERIVED from the table's Claude Code column, so a new row is enforced with no edit
# here: every backtick span (its first token) and every "<Capitalised> tool" phrase. A derived
# token that is also plain English is matched in its KEY form only (`model: <tier>`,
# `isolation:`): the two words in STOPLIST below. Plus a fixed set: subagent_type, TodoWrite,
# AskUserQuestion, .claude/, settings.json, PreToolUse, "Claude Code".
# Matching is case-insensitive ("Opus", "AGENT TOOL") after markdown is neutralised: every
# backtick and `*` (and `__`) becomes a space, same length, so "`Agent` tool" and
# "**Skill** tool" are hits and offsets still line up with the raw line.
# TOOL NAMES (case-sensitive, capitalised): Read, Edit, Write, Bash, Grep, Glob as the Claude
# TOOL, only in these forms: "the X tool" / "`X` tool" (X followed by the word tool), and the
# call form `X(` (also Agent( and Skill( ). Plain English ("read the file", "Write calls are
# atomic", "Bash is fine") never matches.
# FLOOR: the probe also holds a fixed list of every Claude form the table maps today, enforced
# even if its row is deleted; the probe FAILS when the table no longer yields one of them, and
# when a Claude-column cell is neither backticked nor an "X tool" phrase. Narrow forms: `/model`
# only at a word start (not inside a path), `X(` only after whitespace/backtick/line start (not
# `w.Write(p)`), "Workflow tool" only capitalised or backticked, `fork` only backticked. "Only
# at a word start" means: line start or any char that is not [A-Za-z0-9_.] before it, so `(/model)`,
# `"/model"`, `x=Agent(` and `(Agent(` are hits while `w.Write(p)` and `internal/model/` are not.
# A `Write(p)` line inside a fenced Go block stays a hit (the allowlist exempts it). "WORKFLOW TOOL"
# in capitals is out of scope.
# OUT OF SCOPE: a term split across a line break (matching is per line).
#
# SCOPE (core text, real files only, no symlink is followed or scanned: references/ are symlinks
# to these files, so a hit is reported once, at the real file): every *.md under prod-*/ except
# prod-new/modules/** (templates for GENERATED repos, which legitimately name their own host),
# agents/*.md, and every *.md under _shared/ (recursive), minus _shared/hosts.md (the mapping
# itself, which may name every host form and is never scanned).
#
# ALLOWLIST. One entry per line in the fence: `<kind>: <glob> :: <ERE>`. A hit is exempt only
# if an entry's glob matches the file AND its ERE matches on that line with a match that
# CONTAINS the term's span. `frontmatter` entries apply only inside the file's leading `---`
# block. `file` exempts every hit of ONE file: the glob must be an exact path (no * ? [) and the
# ERE must be `.`. An entry that EXEMPTS ZERO hits is stale and FAILS (matching a line is not
# enough); so does a line that is not a valid entry, or an ERE the awk that applies it rejects.
# Any non-zero exit of awk is a FAIL: the probe never reports clean after a failed scan.
#
# Usage: host-vocabulary.sh [--only <glob>] [<root>]   (default root: the repo root above _shared/)
#   --only <glob>  scan only files whose root-relative path matches the glob. For the selftest:
#                  the output says FILTERED, so it can never pass for a full scan. No environment
#                  variable narrows the scan: any VOCAB_* variable in the environment is refused
#                  (staleness is not judged on a partial scan).
#                  (VOCAB_FILTER, the old name, says "use --only"), so CI cannot narrow the gate.
# Output: file:line:term per unexempted hit, then a summary. Exit 0 ok · 1 findings · 2 usage.
set -uo pipefail
export LC_ALL=C

die2() { printf 'host-vocabulary: refusing -- %s\n' "$1" >&2; exit 2; }
# A pipeline whose verdict-deciding output comes from `sort` is only a result if the sort FINISHED: a sort that aborts (the Rust coreutils sort panics with
# SIGABRT, rc 134, when it cannot start a thread under a low container --pids-limit) leaves nothing or a PARTIAL list, and a term list missing terms is a scan
# that finds nothing. chk_sort RC: refuse on a non-zero sort status.
chk_sort() { [[ "$1" -eq 0 ]] || die2 "sort aborted (rc $1): the container's pids limit is probably too low (check-fast peaks near 600 processes and threads: give the container --pids-limit 2048); a partial list is not a result"; }

for v in $(compgen -e | grep '^VOCAB_' || true); do
  if [[ "$v" == VOCAB_FILTER ]]; then die2 "VOCAB_FILTER is no longer supported; use --only <glob>"; fi
  die2 "unknown variable $v: no VOCAB_* environment variable is read"
done
only=""
if [[ "${1:-}" == --only ]]; then [[ $# -ge 2 ]] || die2 "--only needs a glob"; only="$2"; shift 2; fi
[[ $# -le 1 ]] || die2 "usage: host-vocabulary.sh [--only <glob>] [<root>]"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${1:-$here/../..}"
[[ -d "$root" ]] || die2 "usage: '$root' is not a directory"
root="$(cd "$root" && pwd)"
hosts="$root/_shared/hosts.md"
[[ -f "$hosts" ]] || die2 "$hosts not found"

work="$(mktemp -d "${TMPDIR:-/tmp}/host-vocabulary.XXXXXX")" || die2 "cannot create a temp dir"
trap 'rm -rf "$work"' EXIT
fails="$work/fails"; : >"$fails"
fail() { printf 'host-vocabulary: %s\n' "$1" >>"$fails"; }

# ---- the Vocabulary section, its table and its allowlist block ----
sec="$work/section"
awk '/^## Vocabulary/ {on=1; next} /^## / {on=0} on' "$hosts" >"$sec"
if [[ ! -s "$sec" ]]; then
  fail "_shared/hosts.md: no '## Vocabulary' section"
fi
claude_col="$work/claude-col"
awk -F'|' '/^\|/ && NR>0 {print $3}' "$sec" >"$claude_col"
allow="$work/allow"
awk '/^```vocab-allowlist[[:space:]]*$/ {on=1; found=1; next} on && /^```/ {on=0} on {print} END {exit found ? 0 : 3}' "$sec" >"$allow"
[[ $? -eq 0 ]] || { [[ ! -s "$sec" ]] || fail "_shared/hosts.md: no \`\`\`vocab-allowlist block under '## Vocabulary'"; : >"$allow"; }

# ---- terms: label <TAB> ERE (lowercase when flag c) <TAB> flags: w word-bounded, c case-insensitive, s case-sensitive ----
terms="$work/terms"
TAB=$'\t'
esc() { sed -e 's/[].[*^$+?(){}|\\]/\\&/g' -e 's/ /[[:space:]]+/g'; }
# FLOOR: every Claude form the table maps today. The effective set is floor UNION table-derived,
# so deleting a row never stops enforcing its term; and the table must still yield every floor
# token (a deleted row or a broken table is reported as such).
FLOOR=('Agent tool' 'Skill tool' 'Workflow tool' 'run_in_background' 'haiku' 'sonnet' 'opus' 'CLAUDE.md' '/model' 'model' 'isolation' 'fork')
derived="$work/derived"
if [[ -s "$sec" ]]; then
  { grep -o '`[^`]*`' "$claude_col" | sed -e 's/^`//' -e 's/`$//' -e 's/^\([^[:space:]:,]*\).*$/\1/'
    grep -oE '[A-Z][A-Za-z]+ tool' "$claude_col"; } | grep -v '^$' | sort -u >"$derived"; chk_sort "${PIPESTATUS[2]}"
  for tok in "${FLOOR[@]}"; do
    grep -qxF -e "$tok" "$derived" || fail "term list: '$tok' is no longer in the Vocabulary table's Claude column (row deleted or table broken)"
  done
  while IFS= read -r tok; do   # the floor grows with the table: a derived term it does not name is drift
    in_floor=0; for fl in "${FLOOR[@]}"; do [[ "$fl" == "$tok" ]] && { in_floor=1; break; }; done
    (( in_floor )) || fail "term list: the table yields '$tok', which is not in FLOOR (add it to FLOOR in host-vocabulary.sh)"
  done <"$derived"
  # every Claude-column cell must be backticked or an "X tool" phrase, so derivation is unambiguous
  awk -F'|' '/^\|/ { c = $3; if (c ~ /Claude Code form/ || c ~ /^[ -]*$/) next
    if (c !~ /`/ && c !~ /[A-Z][A-Za-z]+ tool/) print c }' "$sec" |
  while IFS= read -r cell; do fail "Claude-column cell is neither backticked nor an 'X tool' phrase (not enforceable): $cell"; done
else : >"$derived"; fi
{
  { printf '%s\n' "${FLOOR[@]}"; cat "$derived"; } | sort -u |
  while IFS= read -r tok; do
    case "$tok" in   # STOPLIST: plain English words, matched in a narrow form only
      model) printf 'model:\tmodel:[[:space:]]*"?(haiku|sonnet|opus|inherit)\twc\n' ;;
      isolation) printf 'isolation:\tisolation:\twc\n' ;;
      fork) printf 'fork\t`fork`\twr\n' ;;
      'Workflow tool') printf 'Workflow tool\tWorkflow[[:space:]]+tool\tws\n'
                       printf 'Workflow tool\t`[Ww]orkflow`[[:space:]]+tool\twr\n' ;;
      /model) printf '/model\t/model\twcb\n' ;;
      *) printf '%s\t%s\twc\n' "$tok" "$(printf '%s' "$tok" | tr 'A-Z' 'a-z' | esc)" ;;
    esac
  done
  chk_sort "${PIPESTATUS[1]}" # this brace group is a pipeline member: the refusal ends it with 2, which the outer check below turns into the probe's exit
  printf 'subagent_type\tsubagent_type\twc\n'
  printf 'TodoWrite\ttodowrite\twc\n'
  printf 'AskUserQuestion\taskuserquestion\twc\n'
  printf '.claude/\t\\.claude/\tc\n'
  printf 'settings.json\tsettings\\.json\twc\n'
  printf 'PreToolUse\tpretooluse\twc\n'
  printf 'Claude Code\tclaude[[:space:]]+code\twc\n'
  printf 'tool-name\t(Read|Edit|Write|Bash|Grep|Glob)[[:space:]]+tool\tws\n'
  printf 'tool-name\t(Agent|Skill|Read|Edit|Write|Bash|Grep|Glob)\\(\twsb\n'
} | sort -u >"$terms"
term_rc=("${PIPESTATUS[@]}")
[[ ${term_rc[0]} -eq 0 ]] || die2 "the term list could not be built (rc ${term_rc[0]}): a partial list is not a result"
chk_sort "${term_rc[1]}"
[[ $(wc -l <"$terms") -ge ${#FLOOR[@]} ]] || die2 "the term list holds fewer terms than the floor (${#FLOOR[@]}): it is truncated"
# every term needs a label and a NON-EMPTY pattern: a `$(printf | tr | esc)` whose process could not start yields an empty pattern, which the awk below reads as "matches
# nothing" -- that term would silently never be searched
term_bad=0; while IFS=$'\t' read -r t_label t_re t_flags t_extra || [[ -n "${t_label:-}" ]]; do [[ -n "$t_label" && -n "$t_re" && -n "$t_flags" && -z "${t_extra:-}" ]] || term_bad=1; done <"$terms"
[[ $term_bad -eq 0 ]] || die2 "the term list holds a term with an empty label or pattern (a helper process could not start): a term nobody searches for is not a clean scan"

# ---- allowlist entries: idx <TAB> kind <TAB> glob <TAB> ERE ----
entries="$work/entries"; : >"$entries"
n=0; ln=0
while IFS= read -r line || [[ -n "$line" ]]; do
  ln=$((ln + 1)); line="${line%$'\r'}"
  [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*# ]] && continue
  if [[ "$line" =~ ^(frontmatter|history|quote|file):[[:space:]]+([^[:space:]]+)[[:space:]]+::[[:space:]]+(.+)$ ]]; then
    kind="${BASH_REMATCH[1]}"; glob="${BASH_REMATCH[2]}"; ere="${BASH_REMATCH[3]}"
    if [[ "$kind" == file && ( "$glob" == *[\*\?\[]* || "$ere" != . ) ]]; then
      fail "malformed allowlist line $ln (a file entry needs an exact path and the ERE '.'): $line"; continue
    fi
    # the SAME awk that applies the entry must accept its ERE (ENVIRON: no escape processing)
    if ! ERE="$ere" awk 'BEGIN { x = match("", ENVIRON["ERE"]) }' >/dev/null 2>&1; then
      fail "malformed allowlist line $ln (the awk in use rejects this ERE): $line"; continue
    fi
    n=$((n + 1)); printf '%d\t%s\t%s\t%s\n' "$n" "$kind" "$glob" "$ere" >>"$entries"
  else
    fail "malformed allowlist line $ln: $line"
  fi
done <"$allow"

# ---- scope: real files only (find -type f never matches a symlink) ----
cd "$root" || die2 "cannot enter $root"
files="$work/files"
# The list is built TWICE, each find into its own file with its exit status CHECKED, and the two lists must be identical: a lister that died
# half way (SIGPIPE under load, a signal) used to leave a shorter list that was scanned and reported ok. No pipeline's early exit feeds it.
build_list() { # $1 = output file
  local t="$1.parts"
  find . -path './prod-new/modules' -prune -o -path './prod-*' -type f -name '*.md' -print >"$t.a" 2>/dev/null || return 1
  find agents -maxdepth 1 -name '*.md' -type f >"$t.b" 2>/dev/null || [[ ! -d agents ]] || return 1
  find _shared -name '*.md' -type f >"$t.c" 2>/dev/null || [[ ! -d _shared ]] || return 1
  { cat "$t.a"; sed 's|^|./|' "$t.b"; sed 's|^|./|' "$t.c"; } >"$t.d" || return 1
  sed 's|^\./||' "$t.d" >"$t.e" || return 1
  grep -v '^_shared/hosts\.md$' "$t.e" >"$t.f" || [[ $? -eq 1 ]] || return 1   # 1 = nothing left, judged below
  sort -u "$t.f" >"$1" || return 1
}
build_list "$files" || die2 "the file lister failed (a find, a filter or a sort exited non-zero; a sort abort usually means the container pids limit is too low: check-fast peaks near 600 processes and threads: give the container --pids-limit 2048): nothing was checked"
build_list "$files.again" || die2 "the file lister failed on its second pass: nothing was checked"
cmp -s "$files" "$files.again" || die2 "the file list is not stable between two passes (a truncated listing?): nothing was checked"
# a floor from the tree itself: every agents/*.md the shell can see must be in the list
agents_floor=0; for f in agents/*.md; do [[ -f "$f" ]] && agents_floor=$((agents_floor + 1)); done
if [[ -n "$only" ]]; then
  while IFS= read -r f; do
    # shellcheck disable=SC2254 # --only and allowlist globs are meant to glob
    case "$f" in $only) printf '%s\n' "$f" ;; esac
  done <"$files" >"$files.f"; mv "$files.f" "$files"
  printf 'host-vocabulary: FILTERED scan (--only %s): this is NOT a full scan\n' "$only"
fi
nfiles=$(wc -l <"$files"); nfiles=$((nfiles + 0))
[[ $nfiles -gt 0 ]] || die2 "no core text files under $root: nothing was checked"
[[ -n "$only" || $nfiles -ge $agents_floor ]] || die2 "only $nfiles core text file(s) listed but agents/ alone holds $agents_floor: the listing is truncated"

applies="$work/applies"; : >"$applies"
while IFS="$TAB" read -r idx kind glob ere; do
  while IFS= read -r f; do
    # shellcheck disable=SC2254 # allowlist globs are meant to glob
    case "$f" in $glob) printf '%s\t%s\n' "$f" "$idx" >>"$applies" ;; esac
  done <"$files"
done <"$entries"
scanlist=(); while IFS= read -r f; do scanlist+=("$f"); done <"$files"

out="$work/hits"; : >"$out"; : >"$work/used"; : >"$work/ninfo"
awk -v terms="$terms" -v entries="$entries" -v applies="$applies" -v hits="$out" -v used="$work/used" -v ninfo="$work/ninfo" '
function isword(c) { return c ~ /^[[:alnum:]_]$/ }
function contained(line, ere, ts, te,    s, off, st, en, guard, rs, rl) {
  s = line; off = 0; guard = 0
  while (s != "" && match(s, ere) && guard++ < 200) {
    rs = RSTART; rl = RLENGTH
    st = off + rs; en = st + rl - 1
    if (rl > 0 && st <= ts && en >= te) return 1
    if (substr(ere, 1, 1) == "^") return 0
    off += rs; s = substr(s, rs + 1)
  }
  return 0
}
BEGIN {
  nt = 0
  while ((getline l < terms) > 0) { split(l, a, "\t"); nt++; tl[nt] = a[1]; tre[nt] = a[2]; tf[nt] = a[3] }
  while ((getline l < entries) > 0) { split(l, a, "\t"); ek[a[1]] = a[2]; ere[a[1]] = a[4]; ex[a[1]] = 0 }
  while ((getline l < applies) > 0) { split(l, a, "\t"); ap[a[1]] = ap[a[1]] " " a[2] }
}
FNR == 1 { fmst = ($0 == "---") ? 1 : 2; nlist = split(ap[FILENAME], mine, " ") }
{
  line = $0
  infm = (fmst == 1)
  if (FNR > 1 && fmst == 1 && line == "---") fmst = 2
  nl = line; gsub(/[`*]/, " ", nl); gsub(/__/, "  ", nl); ll = tolower(nl)
  for (t = 1; t <= nt; t++) {
    src = (tf[t] ~ /r/) ? line : ((tf[t] ~ /c/) ? ll : nl)
    s = src; off = 0; guard = 0
    while (s != "" && match(s, tre[t]) && guard++ < 200) {
      rs = RSTART; rl = RLENGTH
      st = off + rs; en = st + rl - 1
      ok = (rl > 0)
      if (ok && tf[t] ~ /w/) {
        if (st > 1 && isword(substr(src, st - 1, 1)) && isword(substr(src, st, 1))) ok = 0
        if (isword(substr(src, en + 1, 1)) && isword(substr(src, en, 1))) ok = 0
      }
      if (ok && tf[t] ~ /b/) { pv = (st > 1) ? substr(src, st - 1, 1) : " "; if (pv ~ /^[A-Za-z0-9_.]$/) ok = 0 }
      if (ok) {
        hit = 0
        for (i = 1; i <= nlist; i++) {
          e = mine[i]
          if (ek[e] == "frontmatter" && !infm) continue
          if (ek[e] == "file" || contained(line, ere[e], st, en)) { ex[e]++; hit = 1 }
        }
        if (hit) nex++
        else print FILENAME ":" FNR ":" tl[t] >> hits
      }
      off += rs; s = substr(s, rs + 1)
    }
  }
}
END { for (e in ek) print e "\t" ex[e] > used; print nex + 0 > ninfo }
' ${scanlist[@]+"${scanlist[@]}"}
arc=$?
[[ $arc -eq 0 ]] || fail "awk exited $arc: the scan did not complete, nothing can be reported clean"

sort -t: -k1,1 -k2,2n -k3,3 -u "$out" >"$out.s"; chk_sort $?
while IFS="$TAB" read -r idx cnt; do
  [[ -n "$only" || "$cnt" -gt 0 ]] || fail "allowlist entry exempts zero hits (stale): $(awk -F'\t' -v i="$idx" '$1==i {print $2": "$3" :: "$4}' "$entries")"
done <"$work/used"

nh=$(wc -l <"$out.s"); nh=$((nh + 0))
nex=$(cat "$work/ninfo" 2>/dev/null); nex=$((${nex:-0} + 0))
nf=$(wc -l <"$fails"); nf=$((nf + 0))
cat "$out.s"; cat "$fails"
if [[ $((nh + nf)) -gt 0 ]]; then
  printf 'host-vocabulary: FAIL -- %d hit(s), %d allowlist/structure error(s), %d file(s)\n' "$nh" "$nf" "$nfiles"
  exit 1
fi
[[ -z "$only" ]] || printf 'host-vocabulary: FILTERED (--only %s), NOT a full scan\n' "$only"
printf 'host-vocabulary: ok -- %d file(s), %d exempt hit(s), %d allowlist entries\n' "$nfiles" "$nex" "$n"
