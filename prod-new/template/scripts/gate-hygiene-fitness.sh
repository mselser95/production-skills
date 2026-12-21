#!/usr/bin/env bash
# gate-hygiene-fitness.sh — refuse the shapes a SHELL GATE uses to report
# success while doing nothing.
#
# WHY THIS EXISTS, and why it is separate from error-handling-fitness.sh. That
# gate reads Go, and its subject is the handler that swallows an error. This
# one reads the repo's own scripts/, and its subject is the GATE ITSELF -- the
# thing that decides whether every other check ran. A gate's failures are
# asymmetric: an extractor that stops matching yields an empty measurement, not
# a red row, so the direction it fails in is the direction that flatters.
#
# Every pattern below was MEASURED on 2026-08-27 inside a harness this
# framework wrote to prove a durability property. All four were found by
# mutation, none by reading, and every one produced a confident green. They are
# recorded in _shared/preamble.md §4b; this file is the mechanical half.
#
# WHAT IT CHECKS:
#
#   PKILL-X-FALSE-SUCCESS   `pkill -x <name>` (busybox) matches the command
#                           LINE, not the name, and exits 0 having signalled
#                           nothing. A kill that succeeded is not a process
#                           that died: kill by PID, then prove /proc is gone.
#   PREFIX-ASSIGN-EXPAND    `VAR=x cmd --file $VAR/f` -- the assignment applies
#                           to the command, but $VAR expanded BEFORE it took
#                           effect, so the command reads a path nobody is
#                           testing. Use `export VAR=...; cmd`.
#   BARE-GREP-UNDER-SET-E   a bare `grep` whose no-match exit 1 is the PASSING
#                           case, in a script running `set -e`: the gate then
#                           fails exactly on the runs where nothing was wrong.
#   GREPQ-UNDER-PIPEFAIL    `cmd | grep -q p` with `set -o pipefail`: grep -q
#                           exits on first match, the writer takes SIGPIPE and
#                           dies 141, pipefail propagates 141, and the caller
#                           reads "not found" -- so the check inverts EXACTLY
#                           when it succeeds. Capture first, match the variable.
#                           FAILING since 2026-11-27 (it was advisory): see the
#                           note above `grepq_pipe` for the incident. `a || grep
#                           -q p` is not a pipe and is not flagged.
#   BASH-N-AS-VALIDATION    `bash -n` presented as having validated a script.
#                           It parses and executes nothing; a script that dies
#                           on its first line passes it.
#
# EXEMPTIONS. A rule is a measured hazard, but a few lines are the legitimate
# exception (a `bash -n` that tells an unparsable MUTANT from one the cases
# catch guards a mutation; it validates nothing). The only way to say so is an
# inline marker, on the same line or on the comment line directly above it:
#
#     # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation
#     if ! bash -n "$mutant"; then ...
#
# It exempts exactly ONE named rule on exactly ONE line. A marker with no reason
# of at least 12 characters, or naming a rule that does not exist, is itself a
# finding (HYGIENE-OK-INVALID) and exempts nothing. EVERY exemption is printed
# (`exempt  file:line  RULE  reason`) and counted in the summary line, so they
# cannot accumulate unseen. A marker below a trailing `code # hygiene-ok: ...`
# applies to that line only, never to the next one; a marker whose `#` sits
# inside an open quote is not a marker (a string that merely mentions one).
#
# HONEST SCOPE, because a check that overclaims is worse than one that scopes
# itself. This is a TEXT pass over shell sources, not a parse. Known false
# negatives, none of which anything here claims to cover:
#
#   * an indirect kill (a variable holding `pkill -x`, a helper function).
#   * a prefix assignment whose variable is expanded on a later line -- only
#     the same-line shape is detectable this way, and it is the common one.
#   * `grep` inside a command substitution or an `if`, where exit 1 is handled
#     by the construct; those are EXCLUDED deliberately rather than reported,
#     since flagging them would fire on correct code and a gate that fires on
#     correct code gets widened until it is gone.
#   * anything inside a heredoc or a single-quoted block, which this pass does
#     not tokenize.
#   * under bash 3.2 `read` truncates a line at a NUL byte, so a line containing
#     one is judged on its stripped-then-truncated form; bash 4+ and Linux are unaffected.
#
# It has no known false positives over this template, which is the other half
# of the bargain.
#
#   gate-hygiene-fitness.sh              scan EVERY tracked *.sh (git ls-files), judged against the RATCHET
#   gate-hygiene-fitness.sh path [...]   scan only those paths (no ratchet: an explicit scan reports everything)
#
# THE DEFAULT SCOPE WAS `scripts benchmarks` until 2026-12-21. Over all tracked shell on master that is 20 GREPQ-UNDER-PIPEFAIL
# hits, 1 in scope and 19 outside it, which is how 47 new hits in a trial merge's _shared/probes/ file went unseen. A default
# that skips most of the repo is a scan of the wrong thing.
#
# THE RATCHET (benchmarks/gate-hygiene-ratchet.tsv, or $GATE_HYGIENE_RATCHET): the findings that already existed when the scope
# widened, one row each, `file<TAB>RULE<TAB>hash<TAB>reason`. `hash` is the first 12 hex of `git hash-object` over the offending
# line with its leading whitespace trimmed, so an unrelated edit that shifts line numbers does not churn the list. A finding with
# no row FAILS. A row that matches no finding FAILS as stale, so the list only shrinks. Several identical lines in one file need
# one row each. Applies to the default scope only; an absent file is an empty ratchet.
set -uo pipefail
[[ -z "${PROD_UNIT_ROOT:-}" || ( "$PROD_UNIT_ROOT" == /* && -d "$PROD_UNIT_ROOT" && -f "$PROD_UNIT_ROOT/production.yaml" ) ]] || { echo "PROD_UNIT_ROOT is not a unit root (no production.yaml): $PROD_UNIT_ROOT" >&2; exit 2; }
cd "${PROD_UNIT_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}" || exit 2

paths=("$@")
default_scope=0; use_find=1; files=()
if [[ ${#paths[@]} -eq 0 ]]; then
  default_scope=1; paths=(.)
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    use_find=0
    while IFS= read -r f; do [[ -f "$f" ]] && files+=("$f"); done < <(git ls-files '*.sh' 2>/dev/null | sort)
  fi
fi
if (( use_find )); then
  while IFS= read -r f; do files+=("$f"); done < <(
    find "${paths[@]}" -type f -name '*.sh' 2>/dev/null | sort
  )
fi

# ZERO INPUTS IS A FAILURE, NOT A CLEAN RUN. A scan whose file list came back
# empty did the least work possible and would otherwise be indistinguishable
# from a scan that found nothing wrong -- this framework's oldest defect shape.
if [[ ${#files[@]} -eq 0 ]]; then
  printf 'gate-hygiene-fitness: no shell sources found under %s -- a scan of nothing is not a clean scan.\n' "${paths[*]}" >&2
  exit 2
fi

# Contexts in which grep's exit 1 is already handled by the construct around
# it. Single-quoted so the backtick stays a literal.
guarded='(\|\||&&|if |while |until |\$\(|`)'
# The prefix-assignment shape. Single-quoted for the same reason `guarded` is:
# an unquoted `;` or `|` inside [[ =~ ]] is parsed by bash as syntax, not as
# pattern, and it reports the error on a line number that is not the mistake.
# This file has now hit that twice while being written, which is a fair
# argument for the rule it enforces two lines down.
prefix_assign='^[[:space:]]*([A-Za-z_][A-Za-z_0-9]*)=[^[:space:];&|]+[[:space:]]+([^;&|]*)$'
pkill_x='pkill[[:space:]]+(-[a-zA-Z0-9]+[[:space:]]+)*-[a-zA-Z]*x'
grepq_pipe='(^|[^|])\|[[:space:]]*grep[[:space:]]+(-[a-zA-Z]*[[:space:]]+)*-[a-zA-Z]*q'
findings=0; exempts=0
KNOWN_RULES=' PKILL-X-FALSE-SUCCESS PREFIX-ASSIGN-EXPAND BARE-GREP-UNDER-SET-E GREPQ-UNDER-PIPEFAIL BASH-N-AS-VALIDATION '
hygiene_ok='#[[:space:]]*hygiene-ok:[[:space:]]*([^[:space:]]*)[[:space:]]*(.*)$'
# The quote stripper. A `"` pair NESTED inside `"$( ... )"` used to pair wrongly
# and delete the pipeline inside the substitution, so `r="$(p | grep -q a ...)"`
# was reported clean. The two leading substitutions open the substitution up
# first (`"$(` -> ` $(`, `)"` -> `) `); the plain quote pairs are removed after.
strip_sed="s/\"\$(/ \$(/g; s/)\"/) /g; s/'[^']*'//g; s/\"[^\"]*\"//g"
# GREPQ-UNDER-PIPEFAIL WAS ADVISORY until 2026-11-27, and the reason it gave was
# "latent, not broken": whether the writer takes SIGPIPE depends on whether it is
# still writing when grep exits, so a small `printf` rarely trips it. That was
# measured, and it was true, and it is exactly why it was dangerous: a race is
# not a defect that stays latent, it is one that waits for load. On 2026-11-27 the
# pre-commit hook's `make check-fast` FAILED TWICE in probe-wiring.sh with
# "declared exception 'prod-new/template/scripts/kill-durability.sh' names a probe
# that does not exist" -- the file existed; `printf '%s\n' "${PROBES[@]}" | grep
# -qxF -- "$e"` lost the race on a loaded machine, took 141, and pipefail turned
# the match into a miss. It passed 3/3 when idle, which is what "latent" looks
# like from the outside. Reproduced with a list larger than the pipe buffer: 50 of
# 50 iterations false-FAIL (probe-wiring-selftest.sh case 13).
#
# So it FAILS now. The call sites that had accumulated were fixed in the same
# change (capture the output, match the variable), leaving zero, so promoting it
# costs nothing today and a new one is refused when written. The regex also no
# longer reads `||` as a pipe: `grep -q a <<<"$x" || grep -q b <<<"$x"` has no
# writer to kill, and two advisories of the four were exactly that.
# The one-pass sed output lives in a temp file; remove it on every way out
# (normal end, early exit, INT/TERM -- bash runs the EXIT trap for those).
strip_tmp=""
trap '[[ -n "$strip_tmp" ]] && rm -f "$strip_tmp"' EXIT
# bash 3.2 (macOS) can finish and exit 0 after a SIGINT that killed only a child; exit 130 explicitly, as Linux bash does.
trap 'exit 130' INT
# The ratchet (default scope only). RATCHET is a newline-delimited multiset of `file<TAB>RULE<TAB>hash` keys.
RATCHET=$'\n'; ratchet_bad=0; ratcheted=0
ratchet_file="${GATE_HYGIENE_RATCHET:-benchmarks/gate-hygiene-ratchet.tsv}"
if (( default_scope )) && [[ -r "$ratchet_file" ]]; then
  while IFS=$'\t' read -r rf rr rh rreason || [[ -n "$rf" ]]; do
    [[ -z "$rf" || "$rf" == \#* ]] && continue
    if [[ -z "$rr" || -z "$rh" || -z "$rreason" ]]; then
      printf '  ratchet row is not file<TAB>RULE<TAB>hash<TAB>reason: %s\n' "$rf" >&2; ratchet_bad=$((ratchet_bad+1)); continue
    fi
    RATCHET+="$rf"$'\t'"$rr"$'\t'"$rh"$'\n'
  done < "$ratchet_file"
fi
line_hash() { local t="${1#"${1%%[![:space:]]*}"}"; printf '%s\n' "$t" | git hash-object --stdin | cut -c1-12; }
# ratchet_take FILE RULE LINE -- consume one matching row; 0 when the finding is ratcheted.
ratchet_take() {
  local key; key="$1"$'\t'"$2"$'\t'"$(line_hash "$3")"
  [[ "$RATCHET" == *$'\n'"$key"$'\n'* ]] || return 1
  RATCHET="${RATCHET/$'\n'"$key"$'\n'/$'\n'}"
}
# Findings print as they are found, in file order then line order.
report() {
  # An exemption applies to this line and this rule only (set by scan_file).
  [[ "$ex_here" == *" $3 "* ]] && return
  if ratchet_take "$1" "$3" "$line"; then ratcheted=$((ratcheted+1)); return; fi
  if (( per_line )); then
    printf '  %s:%s  %-22s %s\n' "$1" "$2" "$3" "$4"; findings=$((findings+1))
  else
    printf -v one '  %s:%s  %-22s %s\n' "$1" "$2" "$3" "$4"; file_out+="$one"; file_findings=$((file_findings+1))
  fi
}
# list_exempt FILE LINE RULE REASON -- every exemption is shown, never silent.
list_exempt() {
  if (( per_line )); then
    printf '  exempt  %s:%s  %-22s %s\n' "$1" "$2" "$3" "$4"; exempts=$((exempts+1))
  else
    printf -v one '  exempt  %s:%s  %-22s %s\n' "$1" "$2" "$3" "$4"; file_out+="$one"; file_exempts=$((file_exempts+1))
  fi
}
per_line=1; file_out=""; file_findings=0; file_exempts=0; one=""; ex_here=""

# ONE PASS OVER THE WHOLE CORPUS, NOT ONE BASH LOOP OVER EVERY LINE. This gate used to read each file line by line in bash and
# run six regexes on each line: ~130 000 lines in this repo, 14-23 s of the 15 s budget. Every rule needs a literal that most
# lines do not carry (`pkill`, `grep`, `bash -n`, `hygiene-ok:`, or an `X=value ` word at the start), so ONE grep over every
# file keeps only the lines that could trigger a rule, and the unchanged bash rule code below runs on those alone. The
# prefilter is a SUPERSET of every rule's trigger (a rule regex is never looser than its literal), so a line it drops cannot
# have produced a finding; the same grep also answers `set -e` / `pipefail` for every file at once. The line AFTER a marker
# needs no special case: a marker's exemption reaches only the next line, and a next line that triggers nothing has nothing to
# exempt (tests/gate-hygiene-fitness-selftest.sh pins both, and the prefilter itself).
cand_re='pkill|grep|bash[[:space:]]+-n|hygiene-ok:|^[[:space:]]*[A-Za-z_][A-Za-z_0-9]*=[^[:space:];&|]+[[:space:]]'

scan_files=()
for f in ${files[@]+"${files[@]}"}; do
  # This file documents the patterns it hunts, so scanning it finds its own
  # prose. Named explicitly rather than skipped by a wildcard, so a future
  # exclusion has to be argued for.
  [[ "$f" == */gate-hygiene-fitness.sh ]] && continue
  [[ "$f" == */gate-hygiene-fitness-selftest.sh ]] && continue
  scan_files+=("$f")
done

# bash 3.2 has no associative arrays: membership sets are newline-delimited lists, tested with in_set
SET_E=$'\n'; PIPEF=$'\n'
in_set() { [[ $1 == *$'\n'"$2"$'\n'* ]]; }
# `set -e` / pipefail, however it was spelled. The first version of the pipefail line required `-o` as a separate token and
# therefore missed `set -euo pipefail`, which is how almost every script in this repo spells it -- a rule that could not fire,
# found by mutation and not by reading, for the third time in this file. The lesson is in the pattern, not in the regex: a
# detector whose trigger condition is itself a match must be mutated too, not only the thing it detects.
if (( ${#scan_files[@]} )); then
  while IFS= read -r f; do SET_E+="$f"$'\n'; done < <(grep -lE '^[[:space:]]*set[[:space:]]+-[a-z]*e' -- ${scan_files[@]+"${scan_files[@]}"} 2>/dev/null || true)
  while IFS= read -r f; do PIPEF+="$f"$'\n'; done < <(grep -lE '^[[:space:]]*set[[:space:]].*pipefail' -- ${scan_files[@]+"${scan_files[@]}"} 2>/dev/null || true)
fi

# The candidates: file NUL line-number ':' text, one record each, in file order then line order.
c_file=(); c_n=(); c_txt=()
if (( ${#scan_files[@]} )); then
  while IFS= read -r -d '' cf && IFS= read -r rec; do
    c_file+=("$cf"); c_n+=("${rec%%:*}"); c_txt+=("${rec#*:}")
  done < <(grep -aHn --null -E "$cand_re" -- ${scan_files[@]+"${scan_files[@]}"} 2>/dev/null || true)
fi

# The quote-stripped text of every candidate, ONE sed process in all (sed is line for line, so record i there is record i
# here). If sed refuses (an illegal byte sequence aborts it mid-stream), or the counts differ, or no temp file can be made,
# each candidate is stripped by its own sed, which is what this gate did before and reports the same. A read-only filesystem
# must not stop the scan, and the gate must never call a scan it could not do clean.
c_strip=(); strip_ok=0
if (( ${#c_txt[@]} )); then
  if strip_tmp=$(mktemp "${TMPDIR:-/tmp}/hygiene-fitness.XXXXXX" 2>/dev/null); then
    printf '%s\n' ${c_txt[@]+"${c_txt[@]}"} | sed "$strip_sed" > "$strip_tmp" 2>/dev/null && {
      while IFS= read -r l || [[ -n "$l" ]]; do c_strip+=("$l"); done < "$strip_tmp"
      (( ${#c_strip[@]} == ${#c_txt[@]} )) && strip_ok=1
    }
    rm -f "$strip_tmp"; strip_tmp=""
  else
    strip_tmp=""
    printf 'gate-hygiene-fitness: note: cannot create a temp file under %s; scanning line by line (slower, same result).\n' "${TMPDIR:-/tmp}" >&2
  fi
fi

scan_line() { # f n line unquoted -- the rules, unchanged, on one candidate line
  local n="$2" line="$3" unquoted="$4" var rest m_id m_reason pre q
  ex_here="$ex_next"; ex_next=""
  if [[ "$line" == *hygiene-ok:* && "$line" =~ $hygiene_ok ]]; then
    m_id="${BASH_REMATCH[1]}"; m_reason="${BASH_REMATCH[2]}"
    m_reason="${m_reason%"${m_reason##*[![:space:]]}"}"
    pre="${line:0:${#line}-${#BASH_REMATCH[0]}}"
    if [[ "$pre" =~ ^[[:space:]]*$ ]] || { [[ "$pre" =~ [[:space:]]$ && ! "$pre" =~ ^[[:space:]]*# ]] \
         && q="${pre//[^\"]/}" && (( ${#q} % 2 == 0 )) && q="${pre//[^\']/}" && (( ${#q} % 2 == 0 )); }; then
      if [[ -z "$m_id" || "$KNOWN_RULES" != *" $m_id "* ]]; then
        report "$f" "$n" "HYGIENE-OK-INVALID" "exempts nothing: '$m_id' is not a rule of this gate"
      elif (( ${#m_reason} < 12 )); then
        report "$f" "$n" "HYGIENE-OK-INVALID" "exempts nothing: $m_id needs a reason of at least 12 characters"
      else
        list_exempt "$f" "$n" "$m_id" "$m_reason"
        if [[ "$pre" =~ ^[[:space:]]*$ ]]; then ex_next="${ex_next:- }${m_id} "   # a marker on its own line: the NEXT line
        else ex_here="${ex_here:- }${m_id} "; fi                                     # a trailing marker: this line
      fi
      if [[ ! "$pre" =~ ^[[:space:]]*$ ]]; then
        line="$pre"
        [[ "$unquoted" =~ ^(.*)[[:space:]]#[[:space:]]*hygiene-ok:.*$ ]] && unquoted="${BASH_REMATCH[1]}"
      fi
    fi
  fi

  [[ "$line" =~ ^[[:space:]]*# ]] && return 0

  if [[ "$line" == *pkill* && "$line" =~ $pkill_x ]]; then
    report "$f" "$n" "PKILL-X-FALSE-SUCCESS" "exits 0 having signalled nothing; kill by PID and prove /proc is gone"
  fi

  if [[ "$line" == *=* && "$line" =~ $prefix_assign ]]; then
    var="${BASH_REMATCH[1]}"; rest="${BASH_REMATCH[2]}"
    # name-exact: `$cid` is not a use of `cid` inside `$cidd`; the name ends at a non-identifier char or is written `${cid}`
    ref_re="\\\$${var}([^A-Za-z0-9_]|\$)"
    if [[ "$rest" =~ $ref_re || "$rest" == *"\${$var}"* ]]; then
      report "$f" "$n" "PREFIX-ASSIGN-EXPAND" "\$$var expands BEFORE the assignment applies; use: export $var=...; cmd"
    fi
  fi

  if [[ "$line" == *grep* ]] && in_set "$SET_E" "$f" && [[ "$line" =~ ^[[:space:]]*grep[[:space:]] ]] \
     && [[ ! "$line" =~ $guarded ]]; then
    report "$f" "$n" "BARE-GREP-UNDER-SET-E" "no-match exit 1 is the PASSING case; terminate it explicitly (|| true) and check the count"
  fi

  if (( ! strip_ok )); then
    unquoted=$(printf '%s' "$line" | sed "$strip_sed")
  fi
  if [[ "$unquoted" == *"|"* ]] && in_set "$PIPEF" "$f" && [[ "$unquoted" =~ $grepq_pipe ]]; then
    report "$f" "$n" "GREPQ-UNDER-PIPEFAIL" "grep -q kills the writer with SIGPIPE (141); pipefail turns the MATCH into a false. Capture the output and match the variable"
  fi

  if [[ "$line" == *bash* && "$line" =~ (^|[\;\&\|\(]|if|then|\!)[[:space:]]*bash[[:space:]]+-n[[:space:]] ]]; then
    report "$f" "$n" "BASH-N-AS-VALIDATION" "parses and executes nothing; run the gate, then break what it guards and watch it go red"
  fi
}

ex_next=""; prev_f=""; prev_n=-1
for i in "${!c_file[@]}"; do
  f="${c_file[$i]}"; n="${c_n[$i]}"
  # An exemption written on its own line reaches the line right after it and no further: a gap between candidates means the
  # lines in between triggered nothing, and the exemption lapsed there exactly as it did when every line was read.
  if [[ "$f" != "$prev_f" || "$n" != "$((prev_n + 1))" ]]; then ex_next=""; fi
  scan_line "$f" "$n" "${c_txt[$i]}" "${c_strip[$i]:-}"
  prev_f="$f"; prev_n="$n"
done


stale=0
while IFS=$'\t' read -r rf rr rh; do
  [[ -z "$rf" ]] && continue
  printf '  stale ratchet row (no finding matches it any more; delete it): %s  %s  %s\n' "$rf" "$rr" "$rh"; stale=$((stale+1))
done <<<"$RATCHET"
(( ratcheted )) && printf 'gate-hygiene-fitness: %d pre-existing finding(s) held by %s (owner approval needed to fix).\n' "$ratcheted" "$ratchet_file"

if (( stale || ratchet_bad )); then
  printf 'gate-hygiene-fitness: %d stale and %d malformed ratchet row(s); the ratchet only shrinks.\n' "$stale" "$ratchet_bad" >&2
  exit 1
fi
if (( findings )); then
  printf 'gate-hygiene-fitness: %d finding(s) across %d shell file(s), %d exemption(s).\n' "$findings" "${#files[@]}" "$exempts" >&2
  printf 'Each is a shape measured reporting SUCCESS while doing nothing (see _shared/preamble.md §4b).\n' >&2
  exit 1
fi
printf 'gate-hygiene-fitness: clean -- %d shell file(s), 0 findings, %d exemption(s).\n' "${#files[@]}" "$exempts"
