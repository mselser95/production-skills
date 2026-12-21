#!/usr/bin/env bash
# suite-stamp.sh -- local EVIDENCE that a selftest suite passed on THIS content, for the pre-push guard's PREPUSH_HEAVY=ok.
#
# WHY (2026-12-13): PREPUSH_HEAVY=ok was an honor system ("I already ran the heavy suites it lists in full"). At least three
# pushes used it by agents that had NOT run every listed suite (a suite skipped because it took ~50 s or timed out under load).
# The guard now accepts the acknowledgement only for suites that have a PASSING stamp for the CURRENT input digest.
#
# A STAMP is one small file per (suite, input digest) -- the 12 newest per suite are kept, so the same suite stamped from two worktrees on different
# trees keeps BOTH (one slot per suite let a run in one worktree overwrite another's) -- under ${SUITE_STAMP_DIR:-<git common dir>/suite-stamps}: inside .git, so never committed, ignored by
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
# UPSTREAM CARRY (2026-12-14, p133): the digest alone made every `git merge origin/master` stale every stamp of a whole-tree (`.`) suite, so with ~10
# agents pushing to master a heavy-suite change was un-landable (one agent merged 4 times in ~70 min, re-ran ~8 min of suites each round, never landed).
# A stamp therefore also records COMMIT = HEAD when it was taken (only when the suite's inputs were clean against HEAD; else none and no carry).
# At check time, when the digest differs, the stamp stays valid iff ALL of these hold (UPSTREAM = ${SUITE_STAMP_UPSTREAM:-origin/master}):
#   1. COMMIT is an ancestor of HEAD (a stamp on a tree that is not in the branch's history is stale);
#   2. every input path P that differs between COMMIT and the working tree is in U = diff(merge-base(COMMIT, UPSTREAM)..UPSTREAM), i.e. it was changed
#      UPSTREAM, which master's own CI verified (stop-the-line: a red master refuses pushes);
#   3. P does not overlap B = diff(merge-base(COMMIT, UPSTREAM)..COMMIT), the branch's own changes at stamp time (an upstream + branch edit of one path);
#   4. each P's current content is exactly its content at merge-base(HEAD, UPSTREAM), the upstream commit the branch holds: any edit the branch made
#      AFTER stamping (or an uncommitted one) therefore invalidates the stamp.
# CONTENT CARRY (2026-12-15, p219): the rules above need history, so a rebase/squash (COMMIT not an ancestor), a dirty or untracked file under a `.` row
# at stamp time (no COMMIT), or a stale local origin/master defeated them: 14 of 17 refused guard runs. A stamp therefore ALSO keeps its input MANIFEST
# (path<TAB>blob, the very text the digest hashes; stored once per digest as <stamp dir>/manifests/<digest>.man.gz) and BRANCH = the input paths the branch
# owned at stamp time (working tree vs merge-base(HEAD, UPSTREAM), plus untracked). When the commit rule fails and the digest differs, the stamp stays valid
# iff EVERY path whose blob differs from the manifest (added and removed count) has (a) its CURRENT blob (or absence) equal to its blob at UPSTREAM's tip,
# (b) is not in BRANCH, and (c) is not in the branch's own diff NOW (working tree vs merge-base(HEAD, UPSTREAM), plus untracked). No ancestry, no clean
# anchor. The commit rule stays as the fast path; a stamp written before this (no manifest file, no `bset` line) is judged by the commit rule alone.
# A STALE local UPSTREAM only makes it refuse (current content is not the old tip's), never accept. Residual risk below is unchanged.
# RESIDUAL RISK: the carry does not re-run anything, so a SEMANTIC interaction between disjoint upstream and branch changes (each green alone, red
# together) is not caught by the guard; post-push CI is the catch. Measured in notes/papers/2026-12-13-semantic-merge-conflicts.md: ~1 of 10
# combination reds are semantic. Rule + risk: notes/cycles/2026-12-14-stamp-upstream-carry.md.
#
# Usage:  suite-stamp.sh digest <suite>        print the digest
#         suite-stamp.sh write <suite> <rc> [digest] [commit] [count]   record the run (rc = the suite's exit status; digest and commit = the ones taken BEFORE it ran)
#         suite-stamp.sh anchor <suite>        print HEAD when the suite's inputs are clean against it, else nothing
#         suite-stamp.sh count <suite>         print the case count recorded with a VALID stamp (the exact-digest one, else the newest passing stamp
#                                              that has one); nothing and exit 1 when the stamp is not valid or carries no count. Read by prepush-guard.sh.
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
# ONE FILE PER (suite, digest): stamps live in the clone's .git, shared by every linked worktree, so a suite stamped on two trees keeps both
# (a per-suite slot let one worktree's run overwrite another's; 2026-12-14). stamp_file SUITE DIGEST; stamp_glob SUITE = every stamp of the suite.
stamp_file() { printf '%s/%s.%s.stamp\n' "$(stamp_dir)" "$(printf '%s' "$1" | sha)" "$2"; }
stamp_glob() { printf '%s/%s.*.stamp\n' "$(stamp_dir)" "$(printf '%s' "$1" | sha)"; }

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
manifest() { # SUITE: `path<TAB>blob` of every input file in the WORKING TREE, sorted; its sha256 IS the digest
  local sp=() p
  while IFS= read -r p; do sp+=("$p"); done < <(specs_of "$1")
  [[ -f "$1" ]] || die "no such suite file: $1"
  # `.` already covers the suite file and this script
  # one batched hash-object (a per-file fork made the whole-repo digest take tens of seconds under load)
  # pipefail + an `if` (not `&&`) in the loop: the substitution's status is the PRODUCER's, never the last file's -f test
  local files; files=$(git ls-files -z --cached --others --exclude-standard -- ${sp[@]+"${sp[@]}"} | sort -z | tr '\0' '\n' | while IFS= read -r p; do if [[ -f "$p" ]]; then printf '%s\n' "$p"; fi; done) || die "manifest: the input listing aborted (git ls-files | sort | tr) -- a partial list is not a digest"
  case "$files" in *$'\t'*) die "tab in path" ;; esac
  [[ -n "$files" ]] || return 0
  paste <(printf '%s\n' "$files") <(printf '%s\n' "$files" | git hash-object --stdin-paths)
}
digest() { # SUITE
  local m; m=$(manifest "$1") || exit 2
  if [[ -n "$m" ]]; then printf '%s\n' "$m" | sha; else printf 'empty\n' | sha; fi
}
anchor() { # SUITE: HEAD when the suite's inputs are clean against it (the stamp's tree IS that commit), else nothing
  local sp=() p c; while IFS= read -r p; do sp+=("$p"); done < <(specs_of "$1")
  c=$(git rev-parse -q --verify 'HEAD^{commit}') || return 0
  [[ -z "$(git status --porcelain --untracked-files=all -- ${sp[@]+"${sp[@]}"} 2>/dev/null)" ]] && printf '%s\n' "$c"
  return 0
}
carry_ok() { # SUITE STAMPED_COMMIT: may a stamp taken at that commit stand across upstream-only changes? (rule in the header)
  local s=$1 sc=$2 up=${SUITE_STAMP_UPSTREAM:-origin/master} sp=() p mb m u b wh mh
  [[ -n "$sc" ]] || return 1
  git cat-file -e "$sc^{commit}" 2>/dev/null || return 1
  git rev-parse -q --verify "$up^{commit}" >/dev/null || return 1
  git merge-base --is-ancestor "$sc" HEAD 2>/dev/null || return 1
  mb=$(git merge-base "$sc" "$up") || return 1
  m=$(git merge-base HEAD "$up") || return 1
  while IFS= read -r p; do sp+=("$p"); done < <(specs_of "$s")
  u=$(git diff --no-renames --name-only "$mb" "$up" -- ${sp[@]+"${sp[@]}"}) || return 1
  b=$(git diff --no-renames --name-only "$mb" "$sc" -- ${sp[@]+"${sp[@]}"}) || return 1
  local d1 d2 cand
  d1=$(git diff --no-renames --name-only "$sc" -- ${sp[@]+"${sp[@]}"}) || return 1
  d2=$(git ls-files --others --exclude-standard -- ${sp[@]+"${sp[@]}"}) || return 1
  cand=$(printf '%s\n%s\n' "$d1" "$d2" | sort -u) || { echo "suite-stamp: carry_ok: sort aborted, the stamp is not carried" >&2; return 1; }
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    grep -Fxq -- "$p" <<<"$u" || return 1                                   # not changed upstream: the branch changed it
    if [[ -n "$b" ]]; then ! grep -Fxq -- "$p" <<<"$b" || return 1; fi        # the branch changed it too
    if [[ -f "$p" ]]; then wh=$(git hash-object -- "$p"); else wh=absent; fi
    mh=$(git rev-parse -q --verify "$m:$p" 2>/dev/null) || mh=absent
    [[ "$wh" == "$mh" ]] || return 1                                          # not the upstream content the branch holds
  done <<<"$cand"
  return 0
}
branch_paths() { # SUITE: the input paths the BRANCH owns right now = working tree vs merge-base(HEAD, UPSTREAM), plus untracked; fails when there is no upstream
  local up=${SUITE_STAMP_UPSTREAM:-origin/master} sp=() p mb
  git rev-parse -q --verify "$up^{commit}" >/dev/null || return 1
  mb=$(git merge-base HEAD "$up") || return 1
  while IFS= read -r p; do sp+=("$p"); done < <(specs_of "$1")
  { git diff --no-renames --name-only "$mb" -- ${sp[@]+"${sp[@]}"}; git ls-files --others --exclude-standard -- ${sp[@]+"${sp[@]}"}; } | sort -u
}
mandir() { printf '%s/manifests\n' "$(stamp_dir)"; }
carry_content() { # SUITE STAMPFILE CURMANIFEST: CONTENT carry (rule in the header); needs the stamp's stored manifest and branch set
  local s=$1 f=$2 cur=$3 up=${SUITE_STAMP_UPSTREAM:-origin/master} d mf bs bn p cb ub
  git rev-parse -q --verify "$up^{commit}" >/dev/null || return 1
  d=$(awk -F'\t' '$1=="digest" {print $2; exit}' "$f"); mf="$(mandir)/$d.man.gz"
  [[ -f "$mf" ]] || return 1                                                   # an old stamp: no manifest, the commit rule decides
  grep -q '^bset' "$f" || return 1
  bs=$(awk -F'\t' '$1=="b" {print $2}' "$f")
  bn=$(branch_paths "$s") || return 1
  while IFS=$'\t' read -r p cb; do
    [[ -n "$p" ]] || continue
    ub=$(git rev-parse -q --verify "$up:$p" 2>/dev/null) || ub=absent
    [[ "$cb" == "$ub" ]] || return 1                                           # CHK:upstream-content -- the current content is not upstream's
    if [[ -n "$bs" ]]; then ! grep -Fxq -- "$p" <<<"$bs" || return 1; fi      # CHK:stamp-branch -- the branch owned this path when stamped
    if [[ -n "$bn" ]]; then ! grep -Fxq -- "$p" <<<"$bn" || return 1; fi      # CHK:now-branch -- the branch owns it now
  done < <(awk -F'\t' 'FILENAME==ARGV[1] {M[$1]=$2; next} {C[$1]=$2} END {for (p in M) if (!(p in C)) print p "\tabsent"; else if (C[p]!=M[p]) print p "\t" C[p]; for (p in C) if (!(p in M)) print p "\t" C[p]}' <(gzip -dc "$mf" 2>/dev/null) "$cur")
  return 0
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
  anchor) anchor "$s" ;;
  write)
    rc=${3:-}; case $rc in '' | *[!0-9]*) die "write wants the suite's numeric exit status" ;; esac
    d=${4:-$(digest "$s")} || exit 2; [[ ${#d} == 64 ]] || die "could not compute the digest"
    ac=${5-$(anchor "$s")}
    cnt=${6:-}; case $cnt in *[!0-9]*) cnt="" ;; esac   # the suite's own case count (run-suite.sh, from its output); absent = none recorded
    dir=$(stamp_dir); mkdir -p "$dir" || die "cannot create $dir"
    f=$(stamp_file "$s" "$d"); t=$(mktemp "$dir/.w.XXXXXX") || die "cannot write in $dir"
    # CONTENT CARRY: keep the manifest (path<TAB>blob, content-addressed by the digest it hashes to, so every suite stamped on one tree shares it)
    # and the branch's own input paths; only when the manifest taken NOW is the one the digest was taken on (the tree did not move under the run)
    bl=""; man=$(manifest "$s") || exit 2
    if [[ -n "$man" && "$(printf '%s\n' "$man" | sha)" == "$d" ]] && bp=$(branch_paths "$s" 2>/dev/null); then
      md=$(mandir); mkdir -p "$md" && [[ -f "$md/$d.man.gz" ]] || { mt=$(mktemp "$md/.m.XXXXXX") && printf '%s\n' "$man" | gzip -c > "$mt" && mv -f "$mt" "$md/$d.man.gz"; } || die "cannot write the manifest in $md"
      bl=$(printf 'bset\t1\n'; [[ -z "$bp" ]] || printf '%s\n' "$bp" | sed 's/^/b\t/')
      # keep the 40 newest manifests
      # shellcheck disable=SC2012,SC2046
      rm -f -- $(ls -t "$md"/*.man.gz 2>/dev/null | tail -n +41)
    fi
    { printf 'suite\t%s\ndigest\t%s\nrc\t%s\nutc\t%s\ncommit\t%s\n' "$s" "$d" "$rc" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$ac"; [[ -z "$cnt" ]] || printf 'count\t%s\n' "$cnt"; [[ -z "$bl" ]] || printf '%s\n' "$bl"; } > "$t" && mv -f "$t" "$f" || die "cannot write $f"
    # keep the 12 newest stamps of this suite
    # shellcheck disable=SC2012,SC2046
    rm -f -- $(ls -t $(stamp_glob "$s") 2>/dev/null | tail -n +13)
    ;;
  count)
    bash scripts/suite-stamp.sh check "$s" >/dev/null 2>&1 || exit 1
    d=$(digest "$s") || exit 2
    f=$(stamp_file "$s" "$d"); n=""
    [[ ! -f "$f" ]] || n=$(awk -F'\t' '$1=="count" {print $2; exit}' "$f")
    if [[ -z "$n" ]]; then
      # shellcheck disable=SC2045,SC2046
      for f in $(ls -t $(stamp_glob "$s") 2>/dev/null); do
        [[ "$(awk -F'\t' '$1=="rc" {print $2; exit}' "$f")" == 0 ]] || continue
        n=$(awk -F'\t' '$1=="count" {print $2; exit}' "$f"); [[ -z "$n" ]] || break
      done
    fi
    [[ -n "$n" ]] || exit 1
    echo "$n" ;;
  check)
    while IFS= read -r tool; do
      [[ -n "$tool" ]] || continue
      case "$tool" in
        probe:*) bash "scripts/host-probes/${tool#probe:}.sh" >/dev/null 2>&1 || { echo "host-incapable $tool"; exit 4; } ;;   # a CAPABILITY, not a binary: the repo's own probe script decides
        *) command -v "$tool" >/dev/null 2>&1 || { echo "host-incapable $tool"; exit 4; } ;;
      esac
    done < <(needs_of "$s")
    d=$(digest "$s") || exit 2
    f=$(stamp_file "$s" "$d")
    if [[ -f "$f" ]]; then
      src=$(awk -F'\t' '$1=="rc" {print $2; exit}' "$f")
      [[ "$src" == 0 ]] || { echo failed; exit 1; }
      echo valid; exit 0
    fi
    seen=0
    for f in $(stamp_glob "$s"); do
      [[ -f "$f" ]] || continue
      seen=1
      src=$(awk -F'\t' '$1=="rc" {print $2; exit}' "$f"); scm=$(awk -F'\t' '$1=="commit" {print $2; exit}' "$f")
      if [[ "$src" == 0 ]] && carry_ok "$s" "$scm"; then
        echo "suite-stamp: $s: stamp carried across upstream-only changes (commit $scm)" >&2
        echo valid; exit 0
      fi
      if [[ "$src" == 0 ]]; then
        [[ -n "${cur:-}" ]] || { cur=$(mktemp "${TMPDIR:-/tmp}/suite-stamp-cur.XXXXXX") && manifest "$s" > "$cur"; }
        if carry_content "$s" "$f" "$cur"; then
          echo "suite-stamp: $s: stamp carried by CONTENT (every changed input is upstream's, none the branch's)" >&2
          rm -f "$cur"; echo valid; exit 0
        fi
      fi
    done
    [[ -z "${cur:-}" ]] || rm -f "$cur"
    (( seen )) && echo stale || echo missing
    exit 1 ;;
  *) die "unknown command $cmd" ;;
esac
