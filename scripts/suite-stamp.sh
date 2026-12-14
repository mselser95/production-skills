#!/usr/bin/env bash
# suite-stamp.sh -- local EVIDENCE that a selftest suite passed on THIS content, for the pre-push guard's PREPUSH_HEAVY=ok.
#
# WHY (2026-12-13): PREPUSH_HEAVY=ok was an honor system ("I already ran the heavy suites it lists in full"). At least three
# pushes used it by agents that had NOT run every listed suite (a suite skipped because it took ~50 s or timed out under load).
# The guard now accepts the acknowledgement only for suites that have a PASSING stamp for the CURRENT input digest.
#
# A STAMP is one small file per suite under ${SUITE_STAMP_DIR:-<git common dir>/suite-stamps}: inside .git, so never committed, ignored by
# every tool, and shared by all linked worktrees of the clone. It holds the suite, its input digest, the exit status and the UTC time.
# It is written by scripts/run-suite.sh (the documented way to run one suite; `make suite S=<suite>` calls it) and by the pre-push guard
# for every suite it runs itself. Nothing else writes one.
#
# THE DIGEST is the content key the suite cache uses (scripts/gate-run-cached.sh): sha256 over `path<TAB>content-hash` of every file that
# `git ls-files --cached --others --exclude-standard` lists under the suite's declared inputs (the pathspec columns of its rows in
# benchmarks/suite-inputs.tsv and benchmarks/prepush-extra-inputs.tsv, plus the suite file and this script), read from the WORKING TREE, so
# an unstaged edit changes it and a commit that adds nothing does not. A row that is `.`, `@git`, missing, or a suite with no row is keyed
# on the whole repo (sound, never a hit after any change). The `tool:` columns are not pathspecs and are ignored here.
#
# HOST-INCAPABLE suites are NOT stamped and NOT trusted: benchmarks/prepush-host-needs.tsv (`suite<TAB>tool...`) plus a `tool:docker` column in
# suite-inputs.tsv name what a suite needs on the host. When one of those tools is absent, `check` says `host-incapable` and the guard reports
# "CI runs it" instead of refusing. That is the ONLY escape, it is decided by the host (`command -v`, or for a `probe:<name>` need the exit status of scripts/host-probes/<name>.sh: a capability that is not a binary), never by the caller.
#
# Usage:  suite-stamp.sh digest <suite>        print the digest
#         suite-stamp.sh write <suite> <rc> [digest]   record the run (rc = the suite's exit status; digest = the one taken BEFORE it ran)
#         suite-stamp.sh check <suite>         exit 0 and print `valid` | exit 1 `missing` | `stale` | `failed` | exit 4 `host-incapable <tool>`
# Exit 2: the script itself could not run (never a pass).
# provenance: candidate; ttl: 2027-03-13; pinning: true
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 2
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT) ;; *) unset "$v" ;; esac; done
die() { echo "suite-stamp: $*" >&2; exit 2; }
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi; }

stamp_dir() {
  if [[ -n "${SUITE_STAMP_DIR:-}" ]]; then printf '%s\n' "$SUITE_STAMP_DIR"; return; fi
  local c; c=$(git rev-parse --git-common-dir 2>/dev/null) || die "not inside a git work tree"
  case "$c" in /*) ;; *) c="$PWD/$c" ;; esac
  printf '%s/suite-stamps\n' "$c"
}
stamp_file() { printf '%s/%s.stamp\n' "$(stamp_dir)" "$(printf '%s' "$1" | sha)"; }

specs_of() { # SUITE: its pathspecs, one per line; `.` when unmeasured
  local s=$1 f line flds w n=0 whole=0
  for f in benchmarks/suite-inputs.tsv benchmarks/prepush-extra-inputs.tsv; do
    [[ -r "$f" ]] || continue
    while IFS= read -r line || [[ -n "$line" ]]; do
      case "$line" in '#'* | '' | @*) continue ;; esac
      IFS=$'\t' read -ra flds <<<"$line"
      [[ "${flds[0]}" == "$s" ]] || continue
      for w in "${flds[@]:1}"; do
        case "$w" in tool:* | '') continue ;; . | @git) whole=1 ;; @*) whole=1 ;; *) printf '%s\n' "$w"; n=$((n+1)) ;; esac
      done
    done <"$f"
  done
  if (( whole || n == 0 )); then echo .; else printf '%s\n' "$s" scripts/suite-stamp.sh; fi
}
digest() { # SUITE
  local sp=() p
  while IFS= read -r p; do sp+=("$p"); done < <(specs_of "$1")
  [[ -f "$1" ]] || die "no such suite file: $1"
  # `.` already covers the suite file and this script
  # one batched hash-object (a per-file fork made the whole-repo digest take tens of seconds under load)
  local files; files=$(git ls-files -z --cached --others --exclude-standard -- ${sp[@]+"${sp[@]}"} | sort -z | tr '\0' '\n' | while IFS= read -r p; do [[ -f "$p" ]] && printf '%s\n' "$p"; done)
  case "$files" in *$'\t'*) die "tab in path" ;; esac
  [[ -n "$files" ]] || { printf 'empty\n' | sha; return; }
  paste <(printf '%s\n' "$files") <(printf '%s\n' "$files" | git hash-object --stdin-paths) | sha
}
needs_of() { # SUITE: tools the host must have for the suite, one per line
  local s=$1 line flds w
  if [[ -r benchmarks/prepush-host-needs.tsv ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      case "$line" in '#'* | '') continue ;; esac
      IFS=$'\t' read -ra flds <<<"$line"
      [[ "${flds[0]}" == "$s" ]] && printf '%s\n' "${flds[@]:1}"
    done <benchmarks/prepush-host-needs.tsv
  fi
  if [[ -r benchmarks/suite-inputs.tsv ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      case "$line" in '#'* | '' | @*) continue ;; esac
      IFS=$'\t' read -ra flds <<<"$line"
      [[ "${flds[0]}" == "$s" ]] || continue
      for w in "${flds[@]:1}"; do [[ "$w" == tool:docker ]] && echo docker; done
    done <benchmarks/suite-inputs.tsv
  fi
}

cmd=${1:-}; s=${2:-}
[[ -n "$cmd" && -n "$s" ]] || die "usage: suite-stamp.sh digest|write|check <suite> [rc]"
case "$cmd" in
  digest) digest "$s" ;;
  write)
    rc=${3:-}; case $rc in '' | *[!0-9]*) die "write wants the suite's numeric exit status" ;; esac
    d=${4:-$(digest "$s")} || exit 2; [[ ${#d} == 64 ]] || die "could not compute the digest"
    dir=$(stamp_dir); mkdir -p "$dir" || die "cannot create $dir"
    f=$(stamp_file "$s"); t=$(mktemp "$dir/.w.XXXXXX") || die "cannot write in $dir"
    printf 'suite\t%s\ndigest\t%s\nrc\t%s\nutc\t%s\n' "$s" "$d" "$rc" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$t" && mv -f "$t" "$f" || die "cannot write $f"
    ;;
  check)
    while IFS= read -r tool; do
      [[ -n "$tool" ]] || continue
      case "$tool" in
        probe:*) bash "scripts/host-probes/${tool#probe:}.sh" >/dev/null 2>&1 || { echo "host-incapable $tool"; exit 4; } ;;   # a CAPABILITY, not a binary: the repo's own probe script decides
        *) command -v "$tool" >/dev/null 2>&1 || { echo "host-incapable $tool"; exit 4; } ;;
      esac
    done < <(needs_of "$s")
    f=$(stamp_file "$s")
    [[ -f "$f" ]] || { echo missing; exit 1; }
    sd=$(awk -F'\t' '$1=="digest" {print $2; exit}' "$f"); src=$(awk -F'\t' '$1=="rc" {print $2; exit}' "$f")
    d=$(digest "$s") || exit 2
    [[ "$sd" == "$d" ]] || { echo stale; exit 1; }
    [[ "$src" == 0 ]] || { echo failed; exit 1; }
    echo valid ;;
  *) die "unknown command $cmd" ;;
esac
