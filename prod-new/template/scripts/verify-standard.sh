#!/usr/bin/env bash
# verify-standard.sh — probe every standard dimension and print PASS/FAIL/NA.
#
# This script's OUTPUT IS THE COMPLETION REPORT. It probes EFFECTS, not
# artifacts: it runs the tools, greps the entrypoints for wiring, and reads the
# spec's ratified declines.
#
# The rationale lives in the production-skills repo at
# _shared/verification-probes.md. It is deliberately NOT cited as a relative
# path: this file is VENDORED into each repo as scripts/verify-standard.sh, and
# `../verification-probes.md` resolves to nothing there -- a dangling citation
# in every repo that adopts the standard, which is the citation-vs-tombstone
# defect this file exists to refuse, appearing in its own header.
#
# Usage:  bash verify-standard.sh [repo-root]
#         bash verify-standard.sh --group <suite|dynamic|fuzzbench|static> [--out FILE] [repo-root]
#         bash verify-standard.sh --merge <results.json>... [repo-root]
# Exit:   0 = every probe PASS or NA; 1 = at least one FAIL.
#
# --group runs only that group's rows (so CI can run the groups as parallel
# jobs) and writes a machine-readable results file (default
# .prod/verify-standard/<group>.json). --merge is the aggregator: it refuses
# unless every group is present exactly once, every declared row is accounted
# for exactly once, nothing unknown appears, all files describe THIS commit and
# tree, and no row is FAIL; then it prints the combined table and writes the
# same per-commit evidence record a full run writes. See "SHARDING" below.
#
# Language-specific probes assume Go; adapt the marked blocks for other stacks.

set -uo pipefail

# Portable to macOS /bin/bash 3.2: no `mapfile`, no `declare -A`, no case-conversion
# expansions, and every possibly-empty array expansion is `${a[@]+"${a[@]}"}`.
# --- SHARDING flags (see "SHARDING" below) ----------------------------------
#   verify-standard.sh [repo-root]                      every row, exactly as before
#   verify-standard.sh --group <name> [--out F] [root]  only that group's rows
#   verify-standard.sh --merge <file>...                the aggregator; it merges
#                                                       for the checkout it runs in
# Parsed BEFORE the repo-root positional so `[repo-root]` keeps working. File
# paths are made absolute HERE, before the cd below changes what a relative path
# means.
SHARD_GROUP=""; SHARD_MERGE=0; SHARD_OUT=""; SHARD_FILES=()
_shard_abs() { case "$1" in /*) printf '%s' "$1";; *) printf '%s/%s' "$PWD" "$1";; esac; }
while (( $# )); do
  case "$1" in
    --group) [[ $# -ge 2 && -n "$2" ]] || { echo "verify-standard: --group needs a name" >&2; exit 2; }
             [[ -z "$SHARD_GROUP" ]] || { echo "verify-standard: --group given twice -- one invocation runs ONE group" >&2; exit 2; }
             SHARD_GROUP="$2"; shift 2 ;;
    --out)   [[ $# -ge 2 && -n "$2" ]] || { echo "verify-standard: --out needs a path" >&2; exit 2; }
             SHARD_OUT="$(_shard_abs "$2")"; shift 2 ;;
    --merge) SHARD_MERGE=1; shift
             while (( $# )); do SHARD_FILES+=("$(_shard_abs "$1")"); shift; done ;;
    --) shift; break ;;
    -*) echo "verify-standard: unknown flag '$1'" >&2; exit 2 ;;
    *) break ;;
  esac
done
if (( SHARD_MERGE )) && [[ -n "$SHARD_GROUP$SHARD_OUT" ]]; then echo "verify-standard: --merge takes no --group/--out" >&2; exit 2; fi
if [[ -n "$SHARD_OUT" && -z "$SHARD_GROUP" ]]; then echo "verify-standard: --out only makes sense with --group" >&2; exit 2; fi

# Resolved BEFORE the cd below, and that ordering is the whole point.
#
# The not-probed guard derives the declared dimension list by grepping this
# script. It read "$0", which for the documented invocation
# `bash scripts/verify-standard.sh /path/to/other/repo` is a RELATIVE path --
# and by the time it is read, the cd has already moved out from under it. The
# derivation came back empty and the meta-guard fired with
# `row-derivation FAIL ... the not-probed guard is inert`: a red row on correct
# usage, on exactly the invocation that produced the two best findings of this
# change set (pointing the probe at a C++ repo).
#
# BASH_SOURCE[0] rather than $0 so it is right when sourced as well as executed.
PROBE_SELF=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")
[[ -z "${PROD_UNIT_ROOT:-}" || ( "$PROD_UNIT_ROOT" == /* && -d "$PROD_UNIT_ROOT" && -f "$PROD_UNIT_ROOT/production.yaml" ) ]] || { echo "PROD_UNIT_ROOT is not a unit root (no production.yaml): $PROD_UNIT_ROOT" >&2; exit 2; }
root="${1:-${PROD_UNIT_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}}"
cd "$root" || exit 2

# =============================================================================
# SHARDING. One sequential job is ~5 minutes on a real service, and `go test`
# already saturates a 4-vCPU runner, so backgrounding inside this script gains
# little. Instead the rows are split into GROUPS that separate CI jobs run in
# parallel, each on its own checkout, and an aggregator (`--merge`) proves
# nothing was lost on the way.
#
# EVERY ROW HAS EXACTLY ONE OWNING GROUP, and the owner is DECLARED in this
# source -- never inferred from what a run happened to emit:
#
#   1. CODE REGIONS. Expensive code sits in a gated region
#
#        if shard_run suite; then   # @shard-begin suite
#          ...
#        fi   # @shard-end
#
#      which executes only in a full run or a run of that group. Everything
#      outside a gated region is UNGATED: cheap code (greps, spec reads) that
#      runs in every group, because later rows read the variables it defines
#      and this 5,000-line script has no seam to slice it along. Running it in
#      every shard costs seconds; the expensive ungated tools (lint, govulncheck,
#      the ./cmd link) are themselves gated to `static`.
#   2. A LITERAL row id is owned by the group of the gated region it appears
#      in, or by `static` if it appears only in ungated code.
#   3. An id passed to `implemented_row` is owned by `dynamic` (that helper
#      EXECUTES a named test, and runs only in group dynamic). Its ratified-
#      decline / N/A branches may sit in ungated code: they run in the dynamic
#      shard too, so the owner emits whichever branch the repo takes.
#   4. An id built from a variable is invisible to (2)/(3), so it is declared
#      on a `# @shard-rows <group> <id>...` line below.
#
# row() drops any row whose owner is not the running group, so ungated code
# cannot leak a row into every shard. An id with NO declared owner is never
# dropped -- it reaches the results file and the merge refuses it as unknown
# (fail closed: a new variable-named row cannot silently vanish from CI).
#
# The derivation (shard_owners) REFUSES, and a shard will not run, when the
# declarations contradict each other: an id in two groups' gated regions, an
# implemented_row id in a non-dynamic gated region, a @shard-rows id that is
# also literal, an unbalanced or nested region, or a region marker whose line
# does not gate on the group it names. It also refuses unless the literal ids
# it derives are EXACTLY the set the full run's not-probed guard derives (that
# guard greps every line, comments included): two derivations that drift apart
# would make a full run and a merged run disagree about what "every row" means.
#
# NON-VACUITY ROWS MUTATE SOURCE FILES (`invariants-non-vacuity` edits
# production code and restores it). They are group `dynamic`; a group runs as
# ONE process, strictly sequentially, and one invocation runs at most one group
# (`--group` twice is refused). Two probe processes on ONE checkout serialise on
# the LOCK file below -- and a process that cannot take it within the wait
# EXITS rather than running beside a mutation. In CI every group is its own job
# with its own checkout, so no two groups ever share a tree.
#
# @shard-groups suite dynamic fuzzbench static
# @shard-rows dynamic effect_journal_outbox effect_journal_atomic reconciliation backup_restore_test
# @shard-rows dynamic scalability:bounded_boot scalability:bounded_storage scalability:egress_backpressure
# @shard-rows static cheap-gate advisory-lane
# @shard-rows static ops:RUNBOOK.md ops:SLO.md ops:alerts.md ops:CODEOWNERS
shard_run() { [[ -z "$SHARD_GROUP" || "$SHARD_GROUP" == "$1" ]]; }
shard_groups() { sed -n 's/^# @shard-groups //p' "$PROBE_SELF" | head -1; }
# The literal id set the full run's not-probed guard derives. ONE definition,
# used by that guard and by the parity check in shard_owners.
declared_literal_rows() {
  grep -oE 'row "[a-zA-Z][^"$]*"' "$PROBE_SELF" | sed -E 's/row "([^"]*)"/\1/' | sort -u
}
# shard_owners -> "<id>\t<group>" for every row id this script can emit, or a
# non-zero exit naming each contradiction on stderr.
shard_owners() {
  local own rc
  own=$(awk -v groups="$(shard_groups)" '
    BEGIN { n = split(groups, G, " "); for (i = 1; i <= n; i++) known[G[i]] = 1; err = 0 }
    function bad(m) { print "shard declarations: line " NR ": " m > "/dev/stderr"; err = 1 }
    /^# @shard-rows / {
      g = $3; if (!(g in known)) bad("@shard-rows names unknown group \x27" g "\x27")
      for (i = 4; i <= NF; i++) { if ($i in decl) bad("id \x27" $i "\x27 declared twice in @shard-rows"); decl[$i] = g }
      next }
    /^[[:space:]]*#/ { next }
    /# @shard-begin [a-z]+[[:space:]]*$/ {
      g = $0; sub(/.*# @shard-begin /, "", g); sub(/[[:space:]].*$/, "", g)
      if (cur != "") bad("@shard-begin " g " nested inside " cur)
      if (!(g in known)) bad("@shard-begin names unknown group \x27" g "\x27")
      if ($0 !~ ("^if shard_run " g "; then[[:space:]]+# @shard-begin " g "[[:space:]]*$"))
        bad("@shard-begin " g " must sit on exactly `if shard_run " g "; then   # @shard-begin " g "`")
      cur = g; next }
    /# @shard-end[[:space:]]*$/ {
      if (cur == "") bad("@shard-end without @shard-begin")
      if ($0 !~ /^fi[[:space:]]+# @shard-end[[:space:]]*$/) bad("@shard-end must sit on exactly `fi   # @shard-end`")
      cur = ""; next }
    { rest = $0
      while (match(rest, /row "[a-zA-Z][^"$]*"/)) {
        id = substr(rest, RSTART + 5, RLENGTH - 6)
        if (substr(rest, 1, RSTART - 1) ~ /implemented_$/) { impl[id] = 1; if (cur != "" && cur != "dynamic") bad("implemented_row \x27" id "\x27 inside a gated " cur " region: it only runs in group dynamic") }
        else if (cur != "") { if ((id in gated) && gated[id] != cur) bad("row \x27" id "\x27 is in gated regions of BOTH " gated[id] " and " cur); gated[id] = cur }
        lit[id] = 1
        rest = substr(rest, RSTART + RLENGTH)
      } }
    END {
      if (cur != "") bad("@shard-begin " cur " never closed before end of file")
      for (id in lit) {
        if (id in decl) bad("row \x27" id "\x27 is literal AND declared in @shard-rows -- one declaration per id")
        if (id in impl) { if ((id in gated) && gated[id] != "dynamic") bad("row \x27" id "\x27 is implemented (dynamic) but also gated to " gated[id]); o = "dynamic" }
        else if (id in gated) o = gated[id]
        else o = "static"
        print id "\t" o "\tliteral" }
      for (id in decl) if (!(id in lit)) print id "\t" decl[id] "\tdeclared"
      exit err }
  ' "$PROBE_SELF") || return 1
  # Parity with the full run's own derivation (which greps comments too).
  local mine
  mine=$(awk -F'\t' '$3 == "literal" { print $1 }' <<<"$own" | sort -u)
  if [[ "$mine" != "$(declared_literal_rows)" ]]; then
    echo "shard declarations: the literal row ids derived from CODE lines differ from the full run's not-probed set (a row literal that exists only in a comment?):" >&2
    diff <(printf '%s\n' "$mine") <(declared_literal_rows) >&2
    return 1
  fi
  sort <<<"$own"
}
SHARD_OWN_K=(); SHARD_OWN_G=()
SHARD_REG_S=(); SHARD_REG_E=()
if [[ -n "$SHARD_GROUP" ]] || (( SHARD_MERGE )); then
  if [[ -n "$SHARD_GROUP" ]]; then
    case " $(shard_groups) " in *" $SHARD_GROUP "*) ;; *) echo "verify-standard: unknown group '$SHARD_GROUP' (known: $(shard_groups))" >&2; exit 2;; esac
  fi
  SHARD_OWNERS_TSV="$(shard_owners)" || { echo "verify-standard: refusing to shard -- the row-ownership declarations above are inconsistent" >&2; exit 2; }
  while IFS=$'\t' read -r _id _g _; do [[ -n "$_id" ]] && { SHARD_OWN_K+=("$_id"); SHARD_OWN_G+=("$_g"); }; done <<<"$SHARD_OWNERS_TSV"
  # gated regions as "<first line> <last line>", for shard_order_key
  while read -r _s _e; do [[ -n "$_s" ]] && { SHARD_REG_S+=("$_s"); SHARD_REG_E+=("$_e"); }; done < <(
    awk '/^[[:space:]]*#/ { next } /# @shard-begin [a-z]+[[:space:]]*$/ { s = NR } /# @shard-end[[:space:]]*$/ { print s, NR }' "$PROBE_SELF")
fi

# --- LANGUAGE GUARD: refuse a repo this probe cannot measure -----------------
#
# Roughly sixty lines of this script are Go: `go build ./...`, `go test`,
# `--include='*.go'`, `//go:build` tags, golangci-lint, Go coverage profiles.
# Pointed at a C++ repo they do not fail because the repo is bad -- they fail
# because the probe cannot read it, and a wall of FAILs that say nothing about
# the code is worse than no run at all. It trains whoever reads it to discount
# the rows, which is how a gate stops being believed.
#
# Measured before claiming it, and the measurement corrected me. Disabling this
# guard and running against clcsolutions/risk-engine (C++/CMake) gives:
#
#     PASS 3   FAIL 52   NA 2
#     VERDICT: INCOMPLETE — 52 probe(s) failed
#
# So the honest reason is the NOISE, not a false green: it does not print
# COMPLETE. 52 rows that report the probe's blind spot instead of the repo train
# whoever reads them to discount the rows, which is how a gate stops being
# believed -- and the one finding buried among them cannot be found.
#
# The pass-by-absence shape is real but narrower than I first wrote. Of the
# three rows that passed, `loc-ratio` reported `test/prod = 0.00` as a PASS
# because it counts *.go files and found none. That row is informational by
# design, and it is now explicitly N/A when there is nothing to measure rather
# than PASS -- a "PASS" over zero measured lines is the shape this refuses.
#
# A gate that cannot measure a dimension must go RED or say N/A out loud, never
# pass quietly. Refusing at the top is the version of that which cannot be
# misread.
#
# So: recognised language or no verdict at all. Adding a language means adding
# its commands, not relaxing this.
# --- LANGUAGE ADAPTERS: the dispatch point ------------------------------------
#
# A language other than Go is measured by a `lang_run_<lang>` function defined in
# this block, one per toolchain. It is SELF-CONTAINED: it runs after the argument
# parse and the `cd "$root"` and BEFORE the Go rows, owns its own table and
# verdict, and exits. It never falls through to the Go rows (they would measure
# the probe's blind spot, see the LANGUAGE GUARD). To add a toolchain: define
# `lang_run_<lang>` here, give EVERY language-bound row the equivalent or an
# explicit N/A with a reason, and nothing else changes (the guard asks
# `declare -F`). A language with no adapter is still refused.
#
# The adapter never prints `VERDICT: COMPLETE`: it does not run the
# language-agnostic rows (registries, runbook citations, scenario matrix, SLOs,
# evidence record), and says so in a row of its own rather than in a footnote.
lang_table_row() { # lang_table_row <dimension> <PASS|FAIL|NA> <evidence>
  local ev="${3%%$'\n'*}"
  case "$2" in PASS) LR_PASS=$((LR_PASS + 1));; FAIL) LR_FAIL=$((LR_FAIL + 1));; NA) LR_NA=$((LR_NA + 1));; esac
  if [[ "$2" == PASS && -z "$ev" ]]; then LR_PASS=$((LR_PASS - 1)); LR_FAIL=$((LR_FAIL + 1)); set -- "$1" FAIL "PASS with no evidence"; ev="$3"; fi
  printf '%-34s %-5s %s\n' "$1" "$2" "$ev"
}
lang_report_start() { LR_PASS=0; LR_FAIL=0; LR_NA=0; printf '\n%-34s %-5s %s\n' "DIMENSION" "VERDICT" "EVIDENCE"; printf '%s\n' "$(printf '%0.s-' {1..96})"; }
lang_report_end() { # lang_report_end <lang>
  printf '%s\n' "$(printf '%0.s-' {1..96})"
  printf 'PASS %d   FAIL %d   NA %d\n' "$LR_PASS" "$LR_FAIL" "$LR_NA"
  if (( LR_FAIL )); then echo "VERDICT: INCOMPLETE — $LR_FAIL probe(s) failed ($1 adapter); each is a finding, not a reason to soften the probe."; return 1; fi
  echo "VERDICT: PARTIAL ($1 adapter) — the language-bound rows above were probed; the language-agnostic rows were NOT run, so this is not COMPLETE."
}
# run a tool, capture the verdict and the first line that names the failure
lang_try() { # lang_try <var-prefix> <cmd...> -> sets ${prefix}_rc and ${prefix}_ev (the first line naming the failure)
  local p="$1" out rc ev; shift
  out=$("$@" 2>&1); rc=$?
  ev=$(grep -m1 -E '^(error|warning|FAILED|failures:|test result: FAILED|Diff in)|panicked|error\[' <<<"$out")
  [[ -n "$ev" ]] || ev=$(tail -n 1 <<<"$out")
  printf -v "${p}_rc" '%s' "$rc"; printf -v "${p}_ev" '%s' "$ev"
}
lang_run_rust() {
  if [[ -n "$SHARD_GROUP" ]] || (( SHARD_MERGE )) || [[ -n "$SHARD_OUT" ]]; then
    echo "verify-standard: the rust adapter has no row groups; --group/--out/--merge are Go-only." >&2; exit 2
  fi
  [[ -f Cargo.toml ]] || { echo "verify-standard: PROD_LANG=rust but $root has no Cargo.toml." >&2; exit 2; }
  echo "verify-standard: rust adapter on $root (language-bound rows only)"
  lang_report_start
  local rs_files unsafe_hits b_rc b_ev t_rc t_ev l_rc l_ev f_rc f_ev v_rc v_ev
  rs_files=$(find . -name '*.rs' -not -path './target/*' -not -path './.cache/*' -not -path './.git/*' 2>/dev/null | wc -l | tr -d ' ')
  if ! command -v cargo >/dev/null 2>&1; then
    for d in build tests lint format vuln-scan; do lang_table_row "$d" FAIL "cargo not installed"; done
  else
    # Cargo.lock is the dependency record: every cargo call below is --locked, so a stale lock fails the build row too.
    if [[ -f Cargo.lock ]] && git ls-files --error-unmatch Cargo.lock >/dev/null 2>&1; then lang_table_row dependency-lockfile PASS "Cargo.lock is tracked ($(grep -c '^\[\[package\]\]' Cargo.lock) packages)"
    elif [[ -f Cargo.lock ]]; then lang_table_row dependency-lockfile FAIL "Cargo.lock exists but is not tracked by git"
    else lang_table_row dependency-lockfile FAIL "no Cargo.lock: dependencies are not pinned"; fi
    lang_try b cargo build --workspace --locked --all-targets
    if [[ $b_rc -eq 0 ]]; then lang_table_row build PASS "cargo build --workspace --locked --all-targets ok"; else lang_table_row build FAIL "cargo build failed: ${b_ev:-rc=$b_rc}"; fi
    lang_try t cargo test --workspace --locked
    if [[ $t_rc -eq 0 ]]; then lang_table_row tests PASS "cargo test --workspace --locked ok"; else lang_table_row tests FAIL "cargo test failed: ${t_ev:-rc=$t_rc}"; fi
    lang_try l cargo clippy --workspace --locked --all-targets -- -D warnings
    if [[ $l_rc -eq 0 ]]; then lang_table_row lint PASS "cargo clippy -D warnings clean"; else lang_table_row lint FAIL "clippy reported: ${l_ev:-rc=$l_rc}"; fi
    lang_try f cargo fmt --all --check
    if [[ $f_rc -eq 0 ]]; then lang_table_row format PASS "cargo fmt --check clean"; else lang_table_row format FAIL "cargo fmt --check: ${f_ev:-rc=$f_rc}"; fi
    if [[ ! -f deny.toml ]]; then lang_table_row vuln-scan FAIL "no deny.toml: the dependency audit has no policy"
    elif ! command -v cargo-deny >/dev/null 2>&1; then lang_table_row vuln-scan FAIL "cargo-deny not installed (the template pins it in image.lock)"
    else
      lang_try v cargo deny --locked check
      if [[ $v_rc -eq 0 ]]; then lang_table_row vuln-scan PASS "cargo deny check ok (advisories, licenses, bans)"; else lang_table_row vuln-scan FAIL "cargo deny check failed (needs the advisory db, fails closed): ${v_ev:-rc=$v_rc}"; fi
    fi
  fi
  # race: safe Rust has no data race (Send/Sync are checked by the compiler); the claim holds only while no `unsafe` exists.
  unsafe_hits=$(grep -rEn --include='*.rs' '(^|[^[:alnum:]_"])unsafe[[:space:]]+(\{|fn|impl|trait|extern)' --exclude-dir=target --exclude-dir=.cache --exclude-dir=.git . 2>/dev/null | head -n 1 || true)
  if [[ -n "$unsafe_hits" ]]; then lang_table_row race FAIL "unsafe code present and no TSan/miri is wired: ${unsafe_hits%%:*}"
  else lang_table_row race NA "safe Rust: data races are compile errors (Send/Sync); no unsafe in $rs_files .rs files"; fi
  if (( rs_files == 0 )); then lang_table_row loc-ratio NA "no .rs files: nothing to measure"; else lang_table_row loc-ratio NA "informational; $rs_files .rs files (no ratio is gated)"; fi
  lang_table_row coverage NA "no coverage tool is pinned by the rust template (its Makefile: coverage and mutation testing are not claimed early)"
  lang_table_row coverage-ratchet NA "needs coverage; none is pinned by the rust template"
  if [[ -f fuzz/Cargo.toml ]]; then lang_table_row fuzz FAIL "fuzz/ (cargo-fuzz) is declared but this adapter does not run it"; else lang_table_row fuzz NA "no fuzz/ target declared; cargo-fuzz is not pinned by the rust template"; fi
  lang_table_row property-tests NA "proptest is not pinned by the rust template; property tests run inside the tests row if present"
  lang_table_row benchmarks NA "no benchmark tool is pinned by the rust template"
  lang_table_row language-agnostic-rows NA "NOT RUN by the rust adapter: registries, runbook citations, scenario matrix, SLOs, evidence record"
  lang_report_end rust
  exit $?
}

lang_run_python() {
  if [[ -n "$SHARD_GROUP" ]] || (( SHARD_MERGE )) || [[ -n "$SHARD_OUT" ]]; then
    echo "verify-standard: the python adapter has no row groups; --group/--out/--merge are Go-only." >&2; exit 2
  fi
  [[ -f pyproject.toml ]] || { echo "verify-standard: PROD_LANG=python but $root has no pyproject.toml." >&2; exit 2; }
  echo "verify-standard: python adapter on $root (language-bound rows only)"
  lang_report_start
  local py_files b_rc b_ev t_rc t_ev l_rc l_ev f_rc f_ev y_rc y_ev k_rc k_ev v_rc v_ev
  py_files=$(find . -name '*.py' -not -path './.venv/*' -not -path './.cache/*' -not -path './.git/*' 2>/dev/null | wc -l | tr -d ' ')
  if ! command -v uv >/dev/null 2>&1; then
    for d in dependency-lockfile build tests lint format typecheck vuln-scan; do lang_table_row "$d" FAIL "uv not installed (the python template runs every gate through uv)"; done
  else
    # uv.lock is the dependency record: every uv call below is --locked, so a stale lock fails the build row too.
    if [[ -f uv.lock ]] && git ls-files --error-unmatch uv.lock >/dev/null 2>&1; then
      lang_try k uv lock --check
      if [[ $k_rc -eq 0 ]]; then lang_table_row dependency-lockfile PASS "uv.lock is tracked and matches pyproject.toml (uv lock --check)"; else lang_table_row dependency-lockfile FAIL "uv lock --check: ${k_ev:-rc=$k_rc}"; fi
    elif [[ -f uv.lock ]]; then lang_table_row dependency-lockfile FAIL "uv.lock exists but is not tracked by git"
    else lang_table_row dependency-lockfile FAIL "no uv.lock: dependencies are not pinned"; fi
    lang_try b uv run --locked python -m compileall -q -x '(^|/)\.(venv|git|cache)(/|$)' .
    if [[ $b_rc -eq 0 ]]; then lang_table_row build PASS "uv sync --locked and python -m compileall ok ($py_files .py files)"; else lang_table_row build FAIL "build (locked sync + compileall) failed: ${b_ev:-rc=$b_rc}"; fi
    lang_try t uv run --locked pytest -q
    if [[ $t_rc -eq 0 ]]; then lang_table_row tests PASS "uv run pytest ok"; else lang_table_row tests FAIL "pytest failed: ${t_ev:-rc=$t_rc}"; fi
    lang_try l uv run --locked ruff check
    if [[ $l_rc -eq 0 ]]; then lang_table_row lint PASS "ruff check clean"; else lang_table_row lint FAIL "ruff check: ${l_ev:-rc=$l_rc}"; fi
    lang_try f uv run --locked ruff format --check
    if [[ $f_rc -eq 0 ]]; then lang_table_row format PASS "ruff format --check clean"; else lang_table_row format FAIL "ruff format --check: ${f_ev:-rc=$f_rc}"; fi
    lang_try y uv run --locked mypy
    if [[ $y_rc -eq 0 ]]; then lang_table_row typecheck PASS "mypy clean"; else lang_table_row typecheck FAIL "mypy: ${y_ev:-rc=$y_rc}"; fi
    if [[ ! -f gates/audit.py ]]; then lang_table_row vuln-scan FAIL "no gates/audit.py: the dependency audit is not wired (the template's audit target)"
    else
      lang_try v uv run --locked python gates/audit.py
      if [[ $v_rc -eq 0 ]]; then lang_table_row vuln-scan PASS "gates/audit.py ok (locked set audited, waivers honoured)"; else lang_table_row vuln-scan FAIL "gates/audit.py failed (needs the advisory service, fails closed): ${v_ev:-rc=$v_rc}"; fi
    fi
  fi
  lang_table_row race NA "no race detector is pinned by the python template; CPython's GIL serialises bytecode but does not make code race-free, so this is not a claim of safety"
  if (( py_files == 0 )); then lang_table_row loc-ratio NA "no .py files: nothing to measure"; else lang_table_row loc-ratio NA "informational; $py_files .py files (no ratio is gated)"; fi
  lang_table_row coverage NA "no coverage tool is pinned by the python template (its README Gates: coverage is not implemented)"
  lang_table_row coverage-ratchet NA "needs coverage; none is pinned by the python template"
  lang_table_row fuzz NA "no fuzzer is pinned by the python template"
  lang_table_row property-tests NA "Hypothesis is pinned but its tests run inside the tests row; no separate row is gated"
  lang_table_row benchmarks NA "no benchmark tool is pinned by the python template"
  lang_table_row language-agnostic-rows NA "NOT RUN by the python adapter: registries, runbook citations, scenario matrix, SLOs, evidence record"
  lang_report_end python
  exit $?
}

PROD_LANG="${PROD_LANG:-}"
if [[ -z "$PROD_LANG" ]]; then
  if [[ -f go.mod ]]; then PROD_LANG=go
  elif [[ -f CMakeLists.txt || -f vcpkg.json || -f conanfile.txt || -f conanfile.py ]]; then PROD_LANG=cpp
  elif [[ -f Cargo.toml ]]; then PROD_LANG=rust
  elif [[ -f pyproject.toml || -f setup.py ]]; then PROD_LANG=python
  elif [[ -f package.json ]]; then PROD_LANG=node
  else PROD_LANG=unknown
  fi
fi
if [[ "$PROD_LANG" != go ]] && declare -F "lang_run_$PROD_LANG" >/dev/null; then
  "lang_run_$PROD_LANG"   # self-contained; exits
  exit $?
fi
if [[ "$PROD_LANG" != go ]]; then
  echo "verify-standard: this probe implements the GO toolchain only; detected '$PROD_LANG' in $root." >&2
  echo "" >&2
  echo "  Refusing to run rather than emitting ~40 rows that measure the probe's blind spot" >&2
  echo "  instead of the repo, and rather than printing a verdict over dimensions that were" >&2
  echo "  never looked at: the language-agnostic rows (registries, runbook citations, scenario" >&2
  echo "  matrix, observability contracts, SLOs, evidence record) WOULD pass here, and a" >&2
  echo "  COMPLETE verdict on that basis is exactly the false green this standard exists to" >&2
  echo "  refuse." >&2
  echo "" >&2
  echo "  To add a toolchain, give it the equivalent of every language-bound row -- build," >&2
  echo "  unit tests, race (TSan for C++), coverage + per-package ratchet, lint, fuzz, and" >&2
  echo "  benchmarks -- and wire them here. A row with no equivalent must be an explicit," >&2
  echo "  ratified N/A with a reason, never a silent skip." >&2
  echo "" >&2
  echo "  Override with PROD_LANG=go only if this genuinely IS a Go repo the detection missed." >&2
  exit 2
fi

# Two concurrent probe runs in the same repo fight over Go's fuzz cache and
# produce a spurious "setup failed" — serialize on a lock file instead of
# reporting a false FAIL.
#
# The key is the PHYSICAL path of the checkout, not the argument as typed: `.`,
# a relative path and an absolute one used to hash to three different locks for
# one tree. And a process that cannot take the lock EXITS instead of running
# anyway: proceeding after the wait used to put two probes on one tree -- one of
# them possibly mid-way through a non-vacuity mutation of production source --
# and its EXIT trap then deleted the lock it never held.
LOCK="${TMPDIR:-/tmp}/prod-probe-$(pwd -P | shasum | cut -c1-12).lock"
_locked=0
# The lock is a FILE taken by an exclusive create (noclobber opens with O_EXCL), not `mkdir`: uutils mkdir can report success to several racers.
# The existence test comes first because noclobber refuses only a REGULAR file: a FIFO planted here would hang the open.
for _ in $(seq 1 "${PROBE_LOCK_TRIES:-120}"); do [[ ! -e "$LOCK" && ! -L "$LOCK" ]] && ( set -C; : >"$LOCK" ) 2>/dev/null && { _locked=1; break; }; sleep 5; done
if (( ! _locked )); then
  echo "verify-standard: another probe holds $LOCK on this checkout; refusing to run beside it (a non-vacuity row may be mutating source). Remove the file if no probe is running." >&2
  exit 2
fi
# Restore any in-flight mutation before anything else. The non-vacuity check
# below deliberately edits PRODUCTION source files, and a probe killed between
# the edit and its restore would otherwise leave the working tree holding a file
# with a ratified invariant switched off -- plus an untracked backup -- where a
# routine `git add -A` would commit both. The tool that makes the mess has to be
# the tool that cleans it, on every exit path, not just the happy one.
restore_mutations() {
  local bak
  # A registry mutation (git patch) in flight when the probe died.
  if [[ -n "${REG_ARMED:-}" ]]; then
    git apply -R --check "$REG_ARMED" 2>/dev/null && git apply -R "$REG_ARMED" 2>/dev/null
    REG_ARMED=""
  fi
  while IFS= read -r bak; do
    [[ -n "$bak" ]] || continue
    mv -f "$bak" "${bak%.nvbak}" 2>/dev/null
  done < <(find . -name '*.nvbak' -type f 2>/dev/null)
}
trap 'restore_mutations; rm -f "$LOCK"' EXIT INT TERM

# ...and ACTUALLY run it now, which the comment above has promised since it was
# written while the function had exactly two references: its definition and the
# trap. The trap cannot catch SIGKILL, and packages 003 and 004 mutate the SAME
# file: killed mid-003, health.go is left with TickFreshnessOK dropped from the
# ready formula, and the NEXT run made it permanent -- 003 bails at
# find-string-gone, but 004's find-string is still present, so its
# `cp "$nv_file" "$nv_file.nvbak"` overwrote the good backup with the already
# mutated file and the closing mv restored the mutation for good.
#
# Restoring first also means a leftover .nvbak can never be silently committed
# by a routine `git add -A` between two runs.
restore_mutations

# nv_package_reason <package> <extracted-fields> -- why this package cannot be
# mutated, or EMPTY if it can. Four distinct reasons, deliberately not merged:
#
#   unparseable          the extractor could not read the file -- an ENVIRONMENT
#                        gap. Reported identically to "no check" once, which
#                        sent a reader to inspect four correct YAML files
#                        instead of the interpreter error in the same log.
#   no-executable-check  the package declares nothing -- an AUTHORING gap.
#   no-such-file         it names a source file that does not exist.
#   find-string-gone     the mutation no longer applies: the evidence DECAYED,
#                        which is not the same as evidence that was never true
#                        but is reported just as loudly.
#
# A function rather than inline branches because the selftest sources it and
# drives all four, instead of grepping this file for their names -- a grep
# cannot tell a branch that works from a branch that is dead, and one of these
# was measured passing against `if false; then`.
nv_package_reason() {
  local pkg="$1" fields="$2" file test find
  [[ "${fields%%$'\n'*}" == "PARSE-ERROR" ]] && { printf 'unparseable'; return; }
  file=$(sed -n 1p <<<"$fields"); test=$(sed -n 2p <<<"$fields"); find=$(sed -n 3p <<<"$fields")
  # A package with no executable check is UNVERIFIED, and unverified is not a
  # softer kind of verified. Tolerating it with a PASS meant three of four
  # invariants could carry nothing at all and the row would still be green as
  # long as one worked -- the same "some evidence exists somewhere" reasoning
  # the keyword grep used.
  [[ -z "$file" || -z "$test" || -z "$find" ]] && { printf 'no-executable-check'; return; }
  [[ -f "$file" ]] || { printf 'no-such-file'; return; }
  FIND="$find" python3 -c 'import os,sys; sys.exit(0 if os.environ["FIND"] in open(sys.argv[1]).read() else 1)' "$file" \
    || { printf 'find-string-gone'; return; }
  return 0
}

# cited_function / executed_function <package> -- the two halves the citation
# row compares, each read through extract_pkg_fields so there is ONE parser.
#
# Split out as functions for the same reason classify_mutation_result was: the
# selftest sources them and drives them against scratch packages, instead of
# grepping this file for a string, which cannot tell a working branch from a
# dead one. Sourcing also means the selftest cannot drift into testing a copy.
cited_function()    { sed -n 6p <<<"$(extract_pkg_fields "$1")"; }
executed_function() { sed -n 2p <<<"$(extract_pkg_fields "$1")"; }

# citation_drift <package> -- prints the drift description, or nothing.
citation_drift() {
  local fn red
  fn=$(cited_function "$1"); red=$(executed_function "$1")
  [[ -z "$fn" ]] && return 0
  [[ "$red" == "$fn" ]] && return 0
  printf '%s:cites=%s,executes=%s' "$(basename "$1")" "$fn" "$red"
}

# extract_pkg_fields <ratify-queue package> -- SIX lines on stdout:
#   file, expect_red, find, replace, requires_tags, test.function
#
# ONE parser for these packages, used by the non-vacuity row and by the
# citation row. See the comment inside for what having two cost.
extract_pkg_fields() {
  PKG="$1" python3 - <<'PYNV' 2>/dev/null
import os, sys

want = ("file", "expect_red", "find", "replace", "requires_tags")
# `function` lives under a `test:` block, not under non_vacuity_check, and
# it is read HERE so there is exactly one parser for these packages. The
# citation check used to re-derive expect_red with awk, and the two
# disagreed in BOTH directions: `expect_red:Foo` (no space) made the awk
# return empty and the drift check silently SKIP while the row printed
# PASS "cited test resolves AND matches", and a legally single-quoted
# `expect_red: 'Foo'` made it report a false FAIL. Two parsers for one
# field is two chances to be wrong about it.
cited = ""
found = {}
inblock = False
intest = False
try:
    lines = open(os.environ["PKG"], encoding="utf-8").read().splitlines(True)
except Exception as exc:                      # unreadable, wrong encoding, gone
    print("PARSE-ERROR", exc, file=sys.stderr)
    print("PARSE-ERROR")
    sys.exit(1)
for raw in lines:
    line = raw.rstrip("\n")
    if line.startswith("non_vacuity_check:"):
        inblock = True
        intest = False
        continue
    if line.startswith("test:"):
        intest = True
        inblock = False
        continue
    if intest:
        if line and not line[0].isspace():
            intest = False
        else:
            s = line.strip()
            if s.startswith("function:"):
                v = s.partition(":")[2].strip()
                if len(v) >= 2 and v[0] == v[-1] and v[0] in "'\"":
                    v = v[1:-1]
                cited = v
            continue
    if inblock:
        # any new top-level key ends the block
        if line and not line[0].isspace():
            break
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if ":" not in stripped:
            continue
        key, _, value = stripped.partition(":")
        key = key.strip()
        if key not in want:
            continue
        value = value.strip()
        # strip exactly one layer of matching quotes, then unescape a doubled
        # single quote (YAML's own escape inside single-quoted scalars)
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
            quote = value[0]
            value = value[1:-1]
            if quote == "'":
                value = value.replace("''", "'")
            else:
                # DOUBLE-quoted YAML scalars carry escapes, and Go source is
                # full of tabs -- a find-string written as "\t\tif err != nil {"
                # arrives as a literal backslash-t and never matches, which the
                # probe then reports as find-string-gone: a true verdict for a
                # false reason, and the most confusing kind of finding.
                value = (value.replace("\\t", "\t").replace("\\n", "\n")
                              .replace('\\"', '"').replace("\\\\", "\\"))
        found[key] = value
for k in want:
    print(found.get(k, ""))
print(cited)
PYNV
}

SPEC="${PROD_SPEC_FILE:-production.yaml}"

# THE SPEC WALKERS ARE DEFINED HERE, BEFORE ANY ROW CALLS THEM, and the move
# is a bug fix rather than tidying. `spec_seq_count` lived at line ~1410 and
# the invariants-ratified row calls it at ~693. Bash executes definitions top
# to bottom, so at that point the function did not exist: the call printed
# `spec_seq_count: command not found` ON STDERR and the substitution returned
# EMPTY. The row then PASSED while its evidence read
#
#   invariants-ratified  PASS  " ratified per production.yaml (+ pending ...)"
#
# -- a number-shaped hole where the count belongs, in the row about ratified
# invariants, which is the most load-bearing dimension this file scores. It
# was invisible for as long as anyone ran the probe with 2>/dev/null, which
# is how every run in this session was invoked until one was not.
#
# SPEC_AWK_LIB moves with it because the function is useless without it, and
# it was defined at ~1201 -- also after the call site.
SPEC_AWK_LIB='
    function txt(  l) { l=$0; sub(/^[[:space:]]+/, "", l); return l }
    # A TAB IN THE INDENT COUNTS AS DEEP, NOT AS ONE CHARACTER. YAML forbids a
    # tab there, so the file is malformed either way -- but the two wrong
    # answers are not equal. Counting it as one character makes a tab-indented
    # BODY measure narrower than its own header, so the block ends early and
    # its prose is read as a declaration: `spec_field scalability
    # partition_key` returned `ESTO-ES-PROSA` over the real value two lines
    # below. Treating it as deep keeps the prose inside the block, which is the
    # fail-CLOSED direction for a function whose job is to return declared
    # values. Reported by agatticelli.
    function indent_of(  m, lead) {
      m = match($0, /[^ \t]/)
      if (m == 0) return 0
      lead = substr($0, 1, m - 1)
      if (lead ~ /\t/) return 9999
      return m - 1
    }
    # THE COMMENT STRIP THE BASH OPENER HAS, WHICH THIS DID NOT. `.*:` reaches a
    # colon inside a trailing `#` comment, so
    #   partition_key: el-valor-real   # ver nota: |
    # was eaten as a block header and the real value disappeared -- spec_field
    # returned empty. Cut outside quotes, for the same reason as next door: a
    # quoted KEY may legitimately contain ` #`.
    function strip_comment(line,   i, c, q, cut) {
      q = ""; cut = 0
      for (i = 1; i <= length(line); i++) {
        c = substr(line, i, 1)
        if (q == "" && (c == "\"" || c == "'"'"'")) { q = c }
        else if (q != "" && c == q) { q = "" }
        else if (q == "" && c == "#" && i > 1 && substr(line, i-1, 1) ~ /[ \t]/) { cut = i; break }
      }
      return (cut ? substr(line, 1, cut - 1) : line)
    }
    function is_block_header(line,  l) {
      l = strip_comment(line)
      return (l ~ /^(.*:[[:space:]]*)?((&[^[:space:]]+|![^[:space:]]*)[[:space:]]+)*[|>]([0-9]+[+-]?|[+-][0-9]*)?[[:space:]]*$/)
    }
'

spec_seq_count() {   # spec_seq_count <top-level-key> -> number of `- ` items
  awk -v block="$1" "$SPEC_AWK_LIB"'
    $0 ~ "^" block ":" {f=1;next}
    f && /^[a-z_]+:/ {f=0}
    f {
      ind = indent_of()
      if (inblk) { if ($0 ~ /^[[:space:]]*$/) next; if (ind > blkind) next; inblk = 0 }
      if (is_block_header(txt())) { blkind = ind; inblk = 1; next }
      if ($0 ~ /^[[:space:]]*-[[:space:]]/) c++
    }
    END{print c+0}' "$SPEC" 2>/dev/null
}

# Overridable for the SAME reason REGISTRIES_DIR is: the selftest for the
# non-vacuity checker asserted three of its branches by grepping this script's
# own SOURCE TEXT, and a grep cannot tell a branch that works from a branch
# that is dead -- or, worse, from a branch that is the only outcome. With the
# directory injectable, those branches are driven end to end against crafted
# scratch packages instead.
RATIFY_QUEUE_DIR="${RATIFY_QUEUE_DIR:-.prod/ratify-queue}"
fails=0; passes=0; nas=0
declare -a ROWS
# ROW_KEYS[i] (group runs only) is where ROWS[i] sits in a FULL run's order, so
# the merge can print the groups' rows in exactly the order a full run would.
# The key is "<U> <kind> <region>": U counts the row calls UNGATED code has made
# so far -- the same sequence in every shard, because every shard runs that code
# (a dropped row still counts) -- kind is 0 inside a gated region (sorted before
# the next ungated row), 1 for an ungated row, 2 for a not-probed row; region is
# the gated region's first line. Ties keep emission order. Ordering is cosmetic:
# no merge CHECK depends on it.
declare -a ROW_KEYS
SHARD_U=0
# shard_order_key <id>: record ROW_KEYS for a row about to be emitted; return 1
# (after counting it) when the running group does not own <id>.
shard_order_key() {
  local L=${BASH_LINENO[${#BASH_LINENO[@]}-2]} rs=0 i own=""
  for i in ${SHARD_OWN_K[@]+"${!SHARD_OWN_K[@]}"}; do [[ "${SHARD_OWN_K[i]}" == "$1" ]] && own="${SHARD_OWN_G[i]}"; done
  for i in "${!SHARD_REG_S[@]}"; do
    if (( L >= SHARD_REG_S[i] && L <= SHARD_REG_E[i] )); then rs=${SHARD_REG_S[i]}; break; fi
  done
  if [[ -n "$own" && "$own" != "$SHARD_GROUP" ]]; then
    (( rs )) || SHARD_U=$((SHARD_U+1))
    return 1
  fi
  if (( rs )); then ROW_KEYS+=("$SHARD_U 0 $rs"); else ROW_KEYS+=("$SHARD_U 1 0"); SHARD_U=$((SHARD_U+1)); fi
}

# --- helpers -----------------------------------------------------------------
# go_fail_evidence <captured go test output>: WHY a go test run was red, joined
# with " | ". Every `--- FAIL: <name>` (first 3) followed by the LAST
# `_test.go:N:` line of its output block: go prints log and failure lines in call
# order, so the failing assertion (t.Fatalf) is the last one and anything before
# it is a t.Logf diagnostic. (Measured: a red race row quoted a stalled-socket
# t.Logf and dropped the t.Fatalf six lines later.) With exactly one failing
# test whose block has several such lines, the FIRST is appended as context when
# it differs. With no `--- FAIL`, the notable markers instead. Prints nothing
# when it finds none (the caller keeps its own wording).
go_fail_evidence() {
  local out="$1" ev
  ev=$(awk '
    function flush() { if (name != "") { names[++k] = name; lasts[k] = last; firsts[k] = first } name = ""; first = ""; last = "" }
    /--- FAIL:/ { flush(); if (k < 3) name = $0; next }
    name != "" && /_test\.go:[0-9]+:/ { if (first == "") first = $0; last = $0 }
    END {
      flush()
      for (i = 1; i <= k; i++) {
        printf "%s\n", names[i]
        if (lasts[i] != "") printf "%s\n", lasts[i]
        if (k == 1 && firsts[i] != "" && firsts[i] != lasts[i]) printf "%s\n", firsts[i]
      }
    }
  ' <<<"$out" | sed 's/^[[:space:]]*//' | cut -c1-200)
  if [[ -z "$ev" ]]; then
    ev=$(grep -E 'panic:|bind: address already in use|race detected|\[setup failed\]|build failed' <<<"$out" | sed 's/^[[:space:]]*//' | head -n 3)
  fi
  [[ -n "$ev" ]] && printf '%s' "$ev" | tr '\n' '|' | sed 's/|/ | /g; s/ | $//'
  return 0
}

# The rows that parse YAML run an embedded python3 that imports PyYAML. Without it the import raised
# a traceback that each row then rendered as its evidence. A probe that cannot run is a FAIL with a
# message that names the fix, never a PASS or NA and never a traceback.
PYYAML_MISSING_MSG="PyYAML missing: pip install pyyaml"
py_yaml_ok() { python3 -c 'import yaml' >/dev/null 2>&1; }

row() { # row <dimension> <verdict> <evidence>
  # In a group run, a row OWNED by another group is dropped here, so the ungated
  # code that runs in every shard cannot leak its rows into each of them. An id
  # with no declared owner is kept: the merge then refuses it as unknown.
  if [[ -n "${SHARD_GROUP:-}" ]]; then shard_order_key "$1" || return 0; fi
  # A PASS WITH NO EVIDENCE IS A FAIL.
  #
  # Every PASS in this file is supposed to carry the measurement that earned
  # it. When an extractor stops matching, the measurement silently becomes the
  # empty string and the row passes anyway -- the gate reporting green over a
  # number it never read.
  #
  # Not hypothetical. `coverage` extracts with
  # `grep -oE 'TOTAL COVERAGE: [0-9.]+%'`; a coverage.sh printing any other
  # wording (measured against clcsolutions/risk-engine's
  # "TOTAL LINE COVERAGE (src/, hand-written only): 3.10%") yields nothing, and
  # since the script exited 0 the row rendered exactly:
  #
  #     coverage                           PASS
  #
  # over a repo at 3.10% with no floor. This file already calls an
  # evidence-free FAIL "the worst output a probe can produce"; the same defect
  # in the PASS branch is worse, because nobody goes looking.
  #
  # One guard here catches every future extractor drift, not just this one.
  # Found by a reviewer running the probe against a C++ repo -- the language
  # mismatch was the symptom; this was the disease.
  if [[ "$2" == PASS && -z "${3// /}" ]]; then
    ROWS+=("$1|FAIL|passed with NO evidence: the extractor produced nothing, so this row certifies a measurement it never read")
    fails=$((fails+1))
    return
  fi
  ROWS+=("$1|$2|$3")
  case "$2" in PASS) passes=$((passes+1));; FAIL) fails=$((fails+1));; NA) nas=$((nas+1));; esac
}
# WHO STILL DOES NOT USE THIS, AND WHY — audited 2026-08-29, kept honest rather
# than silently left. Three rows were found taking a COMMENT for code that day
# (tracing-wired-in-prod, observability:log_handler_installed, and the pprof half
# of profiling), each proven by mutation and each now filtered. These greps over
# Go source still do not filter:
#
#   ~1411  grep -rqi "reconcil"          — already a loose keyword probe whose
#                                          verdict is corroborated elsewhere;
#                                          filtering would not change its
#                                          weakness, which is the pattern itself.
#   ~1780  grep -rql 'log/slog'          — gates whether the slog rows run at
#                                          all. A comment naming log/slog would
#                                          switch the block ON, which then FAILS
#                                          honestly on its own checks; the
#                                          failure mode is noisy, not silent.
#   ~1808  slog_plain / slog_ctx         — a RATIO, not a presence test. Comments
#   ~1809                                  would have to appear on both sides to
#                                          shift it, and the row reports the
#                                          numerator and denominator.
#   ~2021  grep -rql "StartSpan" internal/ — evidence text only; named in the
#                                          message, never decisive on its own.
#
# None of these is argued to be safe because it is inconvenient to fix. Each is
# either non-decisive or fails loudly rather than passing quietly — which is the
# distinction that mattered in the three that were fixed. If one is ever made
# decisive, it needs this filter first.
code_lines_only() { # filter `grep -rn` output down to lines that are CODE
  # `grep -rn` prints path:lineno:content. A content that starts with `//` is
  # PROSE, and every row in this file that greps for a call site is one doc
  # comment away from certifying it. Not hypothetical: clc-bitgo-marketdata's
  # internal/platform/obs/tracing.go documents the function by naming
  # `otel.SetTracerProvider` in its doc comment, ten lines above the call --
  # delete the call, keep the sentence, and an unfiltered count still reports a
  # wired provider.
  grep -vE '^[^:]*:[0-9]+:[[:space:]]*//'
}
# One shared exclusion list for EVERY recursive walk of the repo tree below. A
# bare `grep -r .` / `find .` also reads nested checkouts of OTHER branches
# (.claude/worktrees/*), .git, vendor/ and node_modules/, so a test, golden file
# or tracer call there could make a row PASS (or FAIL) for the wrong reason.
# Sites that walk only a NAMED subtree (cmd/, internal/, pkg/) or a file list
# do not need it. Layout caveat: a repo whose real code legitimately lives under
# a directory literally named vendor/ or node_modules/ is not counted.
PROBE_GREP_EXCLUDES=(--exclude-dir=.claude --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=vendor)
PROBE_FIND_EXCLUDES=(-not -path '*/.claude/*' -not -path '*/.git/*' -not -path '*/node_modules/*' -not -path '*/vendor/*')
PROBE_FIND_PRUNE=(\( -name .claude -o -name .git -o -name node_modules -o -name vendor \) -prune -o)
declined() { # declined <key> -> 0 if the spec ratifies this decline
  [[ -f "$SPEC" ]] && grep -qE "^[[:space:]]*-[[:space:]]*$1:" "$SPEC"
}
waived() { # waived <id> -> 0 if a NON-EXPIRED waiver covers this obligation.
  # An unmet required obligation is legal only as a live waiver with an owner
  # and an expiry — never as a spec key invented to hold it, and never once the
  # expiry has passed (check-registries.sh gates that separately).
  local w=registries/waivers.yaml
  [[ -f $w ]] || return 1
  # Order-INDEPENDENT, matching what check-registries.sh was already fixed to
  # do. This required `id:` to sit on the entry's dash line, so a waiver
  # written `- obligation: ... / id: foo` was expiry-checked correctly by
  # check-registries.sh -- whose comment tells the reader key order no longer
  # matters -- and simultaneously invisible here, making the probe report the
  # dimension FAIL as though no waiver existed. It fails closed, so the cost
  # was a confusing red rather than a bypass; a half-applied fix that
  # contradicts the comment next to it is still a defect.
  #
  # `id:` on its own line, at any indentation, whether or not it follows a
  # dash. The id must be the whole value, so `id: foo-bar` does not satisfy a
  # lookup for `foo`.
  grep -qE "^[[:space:]]*(-[[:space:]]*)?id:[[:space:]]*$1[[:space:]]*$" "$w" || return 1
  bash scripts/check-registries.sh >/dev/null 2>&1
}
# classify_mutation_result turns `go test` output into one of DETECTED /
# MUTATION-BREAKS-BUILD / STAYED-GREEN / NO-VERDICT.
#
# A named function on purpose: it is the part of the non-vacuity check that
# decides whether an invariant has teeth, so a selftest has to exercise THIS,
# not a copy of it. It already regressed once as a copy -- the FAIL test used to
# sit after the ok test, so a sibling package's "ok" line matched first and every
# mutation was reported STAYED-GREEN.
classify_mutation_result() {   # <go-test-output> [test-name]
  local out="$1" tname="${2:-}"
  # A test that did not RUN is not a verdict, in either direction. Two live
  # traps, both observed: an integration-tagged invariant test without the tag
  # yields "[no test files]" (neither ok nor FAIL -> NO-VERDICT), and WITH the
  # tag but without a database it self-skips and the package prints a bare
  # "ok" -- which would classify the mutation STAYED-GREEN and accuse a
  # perfectly good invariant of being vacuous. Checking for the skip first is
  # what keeps "not run" from masquerading as either answer.
  # A REAL FAIL OUTRANKS A SIBLING'S "[no test files]".
  #
  # The skip test used to run FIRST, and `go test ./...` prints one line per
  # package: a sibling with no test files puts "[no test files]" in the same
  # output as the `--- FAIL` that proves the mutation was caught. Skip-first
  # then reported NOT-RE-VERIFIED over a genuine detection. It fails CLOSED --
  # the row lands in nv_broken -- so nothing was ever let through, but a
  # correct red reported under the wrong reason is how a correct red gets
  # argued away. Reported by agatticelli.
  #
  # A `--- FAIL` is a DEFINITE verdict about the mutated package; "[no test
  # files]" is the ABSENCE of one about another package. The definite answer
  # wins. The skip test keeps its place above the bare `^ok` branch, which is
  # the case its own comment was written for: a self-skip prints "ok" and
  # would otherwise read as STAYED-GREEN.
  # THE SECOND ARGUMENT, ADDED AT THE RECONCILIATION MERGE (2026-08-26), and
  # the reason it is not just a reordering.
  #
  # Two branches changed this function in OPPOSITE directions, each fixing a
  # real defect the other reintroduces:
  #
  #   fix/probe-block-scalars-and-comment-stripping moved FAIL ABOVE skip,
  #   because a sibling package's "[no test files]" was masking a genuine
  #   `--- FAIL` and reporting a real detection as NOT-RE-VERIFIED.
  #
  #   fix/registry-gate-block-scalars-and-template-rot shipped a selftest case
  #   requiring the OPPOSITE, because with FAIL above skip a run where OUR test
  #   SKIPPED and a SIBLING's test FAILED classifies as DETECTED -- certifying
  #   an invariant that was never measured. That is the fail-OPEN direction and
  #   the more dangerous of the two. Reported by fd1az on binance-marketdata#24.
  #
  # Ordering alone cannot satisfy both, because the question was never which
  # line comes first: it is WHOSE FAIL it is. So the caller passes the test it
  # mutated and the FAIL has to NAME it. With a name, both cases fall out:
  # a sibling's FAIL no longer matches, so the skip branch is reached and the
  # answer is NOT-RE-VERIFIED; our own FAIL matches and is DETECTED even when a
  # sibling printed "[no test files]".
  #
  # The name is OPTIONAL and the unscoped form keeps FAIL above skip, which is
  # the block-scalars ordering. That is deliberate: an unnamed call cannot tell
  # whose FAIL it is, and for that call the masking defect is the live one.
  #
  # WIRED, not merely offered. Branch B shipped the selftest case for this and
  # left both call sites passing one argument, so the scoping would have been
  # inert in production -- a guard that exists only in its own test. The call
  # sites below now pass "$nv_test".
  local _fail_re
  if [[ -n "$tname" ]]; then
    # Anchored to `--- FAIL: <name>` and bounded on the right so a mutation of
    # TestFoo is not certified by a failure of TestFooBar. `/` is allowed for
    # subtests (`--- FAIL: TestFoo/case_1`), which ARE our test failing.
    _fail_re="^[[:space:]]*--- FAIL: ${tname}([[:space:]]|/|\$)"
  else
    _fail_re="^(--- )?FAIL"
  fi
  if grep -qE "build failed|cannot use|undefined:|declared and not used|syntax error" <<<"$out"; then
    echo "MUTATION-BREAKS-BUILD"
  elif grep -qE "$_fail_re" <<<"$out"; then
    echo "DETECTED"
  elif grep -qE "^--- SKIP|no tests to run|\[no test files\]" <<<"$out"; then
    echo "NOT-RE-VERIFIED"
  elif grep -q "^ok" <<<"$out"; then
    echo "STAYED-GREEN"
  else
    echo "NO-VERDICT"
  fi
}

have() { command -v "$1" >/dev/null 2>&1; }
gobin() { echo "$(go env GOPATH)/bin"; }

# --- report pieces, FUNCTIONS so a merged sharded run emits exactly what a full
# run emits (same table, same summary, same per-commit evidence record) ---------
shard_print_table() {
  printf '\n%-34s %-5s %s\n' "DIMENSION" "VERDICT" "EVIDENCE"
  printf '%s\n' "$(printf '%0.s-' {1..96})"
  for r in ${ROWS[@]+"${ROWS[@]}"}; do IFS='|' read -r d v e <<<"$r"; printf '%-34s %-5s %s\n' "$d" "$v" "$e"; done
  printf '%s\n' "$(printf '%0.s-' {1..96})"
  printf 'PASS %d   FAIL %d   NA %d\n' "$passes" "$fails" "$nas"
}
shard_write_record() {

  # Evidence record (dimension 11, reproducibility): one file per commit so the
  # question "under what standard was this commit held?" is answerable later
  # without archaeology. Ephemeral stdout is not a record.
  #
  # The filename is an ATTESTATION, so it must not be able to lie. Stamping
  # `git rev-parse HEAD` onto a run measured on a DIRTY tree produces a record
  # named after a commit it was never measured on — and that is not theoretical:
  # a committed record named <sha>.json once claimed a PASS for a probe row that
  # did not exist in that commit's tree, on a commit whose workflow file was
  # invalid and would have FAILED it. A plausible-looking green attestation for a
  # state that never passed is worse than no record at all.
  #
  # So: a record named <sha>.json means "measured on exactly that commit". A dirty
  # tree gets a name that cannot be mistaken for one, and carries tree_clean:false.
  sha=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
  # .prod/verify-standard/ holds the group results a merge reads; they are the
  # run's own inputs, not a change to the commit (absent in a full run).
  if [[ -n "$(git status --porcelain -- . ':(exclude).prod/verify-standard' 2>/dev/null)" ]]; then
    tree_clean=false
    record=".prod/evidence/dirty-${sha}-$(date -u +%Y%m%dT%H%M%SZ).json"
  else
    tree_clean=true
    record=".prod/evidence/$sha.json"
  fi
  mkdir -p .prod/evidence
  {
    printf '{\n  "commit": "%s",\n' "$sha"
    printf '  "tree_clean": %s,\n' "$tree_clean"
    printf '  "generated_utc": "%s",\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf '  "spec": "%s",\n' "$SPEC"
    printf '  "tier": "%s",\n' "$(grep -m1 -E '^[[:space:]]*tier:' "$SPEC" 2>/dev/null | tr -d ' ' | cut -d: -f2)"
    printf '  "totals": { "pass": %d, "fail": %d, "na": %d },\n' "$passes" "$fails" "$nas"
    printf '  "probes": [\n'
    # ONE python for every row (two per row cost ~4 s on a merge of ~85 rows).
    # Per row it keeps what `IFS='|' read -r d v e` did: the first line only,
    # split on the first two '|', the remainder verbatim; json.dumps for d and e.
    if (( ${#ROWS[@]} )); then
      printf '%s\0' ${ROWS[@]+"${ROWS[@]}"} | python3 -c '
import json, sys
raw = sys.stdin.buffer.read().decode(sys.stdin.encoding, sys.stdin.errors)
out = []
for r in raw.split("\0")[:-1]:
    f = (r.split("\n", 1)[0].split("|", 2) + ["", ""])[:3]
    out.append("    { \"dimension\": %s, \"verdict\": \"%s\", \"evidence\": %s }" % (json.dumps(f[0]), f[1], json.dumps(f[2])))
sys.stdout.write(",\n".join(out))'
    fi
    printf '\n  ]\n}\n'
  } > "$record"
  echo "evidence record: $record${tree_clean:+}"
  [[ "$tree_clean" == true ]] || echo "  (working tree DIRTY: this record is NOT an attestation for commit $sha)"
}
shard_verdict() {
  (( fails == 0 )) || { echo "VERDICT: INCOMPLETE — $fails probe(s) failed; each is a finding, not a reason to soften the probe."; exit 1; }
  echo "VERDICT: COMPLETE — every dimension probed; N/A entries are ratified declines."
}

# shard_state -> "<commit> <tree> <clean|dirty> <fingerprint>" of THIS checkout.
# The fingerprint covers every uncommitted change -- tracked diffs AND the
# content of untracked, non-ignored files -- excluding only the two directories
# this probe itself writes (group results, evidence records), so one run's output
# cannot make the next run look like a different tree.
shard_state() {
  local c t clean fp ex=':(exclude).prod/verify-standard' ex2=':(exclude).prod/evidence'
  c=$(git rev-parse HEAD 2>/dev/null || echo unknown)
  t=$(git rev-parse 'HEAD^{tree}' 2>/dev/null || echo unknown)
  if [[ -z "$(git status --porcelain -- . "$ex" "$ex2" 2>/dev/null)" ]]; then clean=clean; else clean=dirty; fi
  fp=$( { git diff HEAD -- . "$ex" "$ex2" 2>/dev/null
          git ls-files -z --others --exclude-standard -- . "$ex" "$ex2" 2>/dev/null | xargs -0 shasum 2>/dev/null
        } | shasum | cut -c1-16)
  echo "$c $t $clean $fp"
}
shard_probe_sha() { shasum -a 256 "$PROBE_SELF" | cut -c1-64; }
# shard_write_results: the machine-readable file a group run leaves for --merge.
# Rows travel NUL-separated so an evidence string containing a newline or a `|`
# reaches the merge byte for byte.
shard_write_results() {
  local out="${SHARD_OUT:-$PWD/.prod/verify-standard/${SHARD_GROUP}.json}" tmp
  mkdir -p "$(dirname "$out")" || return 1
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/verify-standard.XXXXXX")
  printf '%s\0' ${ROWS[@]+"${ROWS[@]}"} > "$tmp/rows"
  printf '%s\0' ${ROW_KEYS[@]+"${ROW_KEYS[@]}"} > "$tmp/keys"
  printf '%s\n' "$SHARD_OWNERS_TSV" > "$tmp/owners"
  python3 - "$out" "$SHARD_GROUP" "$tmp" "$(shard_state)" "$(shard_probe_sha)" "$passes" "$fails" "$nas" <<'PYW' || { rm -rf "$tmp"; echo "verify-standard: could not write $out" >&2; return 1; }
import json, sys
out, group, tmp, state, probe_sha, p, f, n = sys.argv[1:9]
commit, tree, clean, fp = state.split()
rows = open(tmp + "/rows", "rb").read().decode().split("\0")[:-1]
keys = open(tmp + "/keys", "rb").read().decode().split("\0")[:-1]
if len(rows) != len(keys):
    sys.exit("rows/keys length mismatch %d/%d" % (len(rows), len(keys)))
R = []
for seq, (r, k) in enumerate(zip(rows, keys)):
    d, v, e = (r.split("|", 2) + ["", ""])[:3]
    R.append({"dimension": d, "verdict": v, "evidence": e, "order": [int(x) for x in k.split()] + [seq]})
expected = sorted(l.split("\t")[0] for l in open(tmp + "/owners") if l.strip() and l.split("\t")[1] == group)
doc = {"schema": 2, "probe": "verify-standard", "probe_sha256": probe_sha, "group": group,
       "commit": commit, "tree": tree, "tree_state": clean, "fingerprint": fp,
       "expected": expected, "totals": {"pass": int(p), "fail": int(f), "na": int(n)}, "rows": R}
json.dump(doc, open(out, "w"), indent=1)
PYW
  rm -rf "$tmp"
  echo "results: $out"
}
# shard_merge: the aggregator. It REFUSES (exit 1, every cause listed) unless:
#   - every group in @shard-groups is present exactly once, and nothing else is;
#   - every file was written by THIS probe (same sha256) for THIS checkout (same
#     commit, tree, clean/dirty state and fingerprint);
#   - each file's expected-id list is this script's owned set for its group;
#   - every row came from the group that OWNS its id (an id nobody owns is
#     unknown), and every declared id -- literal and @shard-rows alike -- came
#     from exactly one file.
# Then it rebuilds ROWS in the order a full run prints them (ROW_KEYS), and
# reports exactly what a full run reports: the table, the totals, the
# per-commit evidence record, and the verdict -- FAIL on any FAIL row.
shard_merge() {
  local tmp state
  state=$(shard_state); tmp=$(mktemp -d "${TMPDIR:-/tmp}/verify-standard.XXXXXX")
  printf '%s\n' "$SHARD_OWNERS_TSV" > "$tmp/owners"
  if ! python3 - "$(shard_groups)" "$state" "$(shard_probe_sha)" "$tmp" ${SHARD_FILES[@]+"${SHARD_FILES[@]}"} <<'PYM'
import json, sys
groups, state, probe_sha, tmp, *files = sys.argv[1:]
groups = groups.split()
cur_commit, cur_tree, cur_clean, cur_fp = state.split()
owner = {}
for l in open(tmp + "/owners"):
    if l.strip():
        i, g, _ = l.rstrip("\n").split("\t")
        owner[i] = g
owned = {g: {i for i, o in owner.items() if o == g} for g in groups}
err = []
if not files:
    err.append("no result files given (usage: --merge <group-results.json>...)")
docs = {}
for f in files:
    try:
        d = json.load(open(f))
        assert isinstance(d, dict) and d.get("probe") == "verify-standard" and d.get("schema") == 2
    except Exception as ex:
        err.append(f"{f}: not a verify-standard schema-2 results file ({type(ex).__name__})"); continue
    g = d.get("group")
    if g not in groups:
        err.append(f"{f}: unknown group '{g}' (known: {' '.join(groups)})"); continue
    docs.setdefault(g, []).append((f, d))
for g in groups:
    n = len(docs.get(g, []))
    if n == 0:
        err.append(f"group '{g}' is MISSING -- a skipped, cancelled or failed shard never counts as passed")
    elif n > 1:
        err.append(f"group '{g}' appears {n} times ({', '.join(f for f, _ in docs[g])})")
src = {}
for g, lst in docs.items():
    for f, d in lst:
        if d.get("probe_sha256") != probe_sha:
            err.append(f"{f}: written by a different probe (sha256 {str(d.get('probe_sha256'))[:12]} vs this one's {probe_sha[:12]})")
        for key, want in (("commit", cur_commit), ("tree", cur_tree)):
            if d.get(key) != want:
                err.append(f"{f}: {key} {d.get(key)} is not this checkout's {want} -- results from a different {key}")
        if (d.get("tree_state"), d.get("fingerprint")) != (cur_clean, cur_fp):
            err.append(f"{f}: working-tree state {d.get('tree_state')}/{d.get('fingerprint')} differs from this checkout's {cur_clean}/{cur_fp}")
        if set(d.get("expected", [])) != owned[g]:
            err.append(f"{f}: its expected-id list does not match this script's declarations for group '{g}'")
        for r in d.get("rows", []):
            i = r.get("dimension")
            if i not in owner:
                err.append(f"unknown row '{i}' in {f}: no group owns it in this script's declarations")
            elif owner[i] != g:
                err.append(f"row '{i}' came from group '{g}' ({f}) but is owned by '{owner[i]}'")
            src.setdefault(i, set()).add(f)
for i, fs in sorted(src.items()):
    if len(fs) > 1:
        err.append(f"row '{i}' appears in {len(fs)} files ({', '.join(sorted(fs))})")
for i in sorted(owner):
    if i not in src:
        err.append(f"declared row '{i}' (group {owner[i]}) is missing from every results file")
if err:
    print("MERGE REFUSED:", file=sys.stderr)
    for e in err:
        print("  - " + e, file=sys.stderr)
    sys.exit(1)
# Full-run order: every row carries [U, kind, region, seq] (see ROW_KEYS).
# seq only breaks ties inside one shard, where emission order IS full-run order.
out = [r for g in groups for _, d in docs[g] for r in d["rows"]]
out.sort(key=lambda r: tuple(r.get("order") or [0, 0, 0, 0]))
with open(tmp + "/rows", "wb") as o:
    for r in out:
        o.write(f'{r["dimension"]}|{r["verdict"]}|{r["evidence"]}'.encode() + b"\0")
PYM
  then rm -rf "$tmp"; exit 1; fi
  ROWS=(); while IFS= read -r -d '' _row; do ROWS+=("$_row"); done < "$tmp/rows"
  rm -rf "$tmp"
  passes=0; fails=0; nas=0
  local r
  for r in ${ROWS[@]+"${ROWS[@]}"}; do
    case "$(cut -d'|' -f2 <<<"$r" | head -1)" in PASS) passes=$((passes+1));; FAIL) fails=$((fails+1));; NA) nas=$((nas+1));; esac
  done
  echo "merged ${#SHARD_FILES[@]} group result file(s) for $(cut -d' ' -f1 <<<"$state")"
  shard_print_table
  shard_write_record
  shard_verdict
}
if (( SHARD_MERGE )); then shard_merge; exit 0; fi

if shard_run suite; then   # @shard-begin suite
# --- 1. build + tests --------------------------------------------------------
if go build ./... >/dev/null 2>&1; then row "build" PASS "go build ./... clean"
else row "build" FAIL "go build ./... failed"; fi

# --- the suite runs ONCE, and the PROBE runs it -------------------------------
# `tests`, `race` and `coverage` used to be three executions of the same suite:
# `go test ./...`, `go test ./... -race`, and coverage.sh's own `go test
# -coverpkg`. Measured on a real service: 63 s + 77 s + 78 s = 48% of the whole
# probe. Letting the repo's coverage.sh stand in for any of them was tried three
# ways (a hook handshake, GOFLAGS injection plus a go shim, a completion marker)
# and each leaked a new route to a false PASS, because every one INFERRED a race
# verdict from what a script the repo controls chose to run: a subset of
# packages, -run/-short, `-race=false` after the injected -race, a pipe or
# redirect that swallows go test's exit code. So the inference is gone.
#
# The probe now runs the suite ITSELF, with explicit flags on its own command
# line: `go test ./... -race -count=1`, scope ./..., no -run, no -short, exit
# status taken directly (no pipe), and GOFLAGS CLEARED for that run and for every
# `go list` that decides what it must certify. `tests` and `race` come from runs
# the probe makes, with positive evidence: exit 0 AND every package that has test
# files printed an `ok` line. The repo's scripts cannot influence those two rows.
#
# THE ENVIRONMENT COULD, until GOFLAGS was cleared. An inherited
# `GOFLAGS='-run=^$'`, `-skip=.` or `-short` (a Makefile export, a CI env block)
# made the suite run nothing and print `ok ... [no tests to run]` -- an ok line
# for every package, so tests/race PASS over a red suite. `-race=false` there was
# already harmless (the command-line -race wins); clearing GOFLAGS covers it too.
# What clearing gives up: a repo that NEEDS GOFLAGS (e.g. `-mod=mod`, `-tags=`)
# for its suite to build is measured without it, and will say so by going red.
#
# THE RACE BUILD TAG CHANGES WHICH FILES ARE COMPILED, so a -race run alone
# cannot stand for a plain one. The usual pattern -- `const raceEnabled` in a
# `//go:build race` / `!race` pair, and `if raceEnabled { t.Skip() }` in an
# AllocsPerRun or timing test -- SKIPS under -race a test that FAILS without it:
# tests PASS over a red plain suite (reproduced by the v4 review). So `go list`
# is asked for every package's file sets with AND without -race; each package
# where they differ is ALSO run plain (`go test -count=1 <those>`), and `tests`
# PASSES only when those plain runs pass too. The expected-ok sets are derived
# per build: the race row certifies against `go list -race` (a package whose only
# test file is `//go:build !race` has no tests there and owes no ok line), the
# tests row against plain `go list` (so that package's tests still run, plain).
#
# Coverage still wants a profile. A coverage.sh OPTS IN by carrying the line
# `# coverage-script-api: 2` AND answering `--print-coverpkg` (within a timeout)
# with ONE line that names packages of this module. Then the probe adds
# `-coverpkg=<that> -coverprofile=<tmp>` to the SAME run and hands the profile
# back (COVERAGE_PROFILE), and coverage.sh evaluates floors and ratchet on it
# without running the suite. Otherwise the race run carries no coverage flags and
# coverage.sh runs as it always did, with any INHERITED COVERAGE_PROFILE removed
# (an exported good profile would otherwise be evaluated over a red suite).
#
# WHY A DECLARATION AND NOT A CAPABILITY PROBE ALONE. A legacy script ignores
# `--print-coverpkg` and RUNS THE WHOLE SUITE, so "try the flag and see" costs a
# suite execution on every legacy repo and hangs until the timeout on a slow one.
# Grepping for the two words (the previous detection) opted in a script that
# merely mentions them in a comment. The explicit api line means a legacy script
# is never invoked with the flag at all; validating the answer means a script
# that declares the api but does not implement it is not trusted either; the
# timeout bounds a script that declares it and then runs the suite anyway.
#
# RUN COUNTS (go test executions of the suite):
#   green, coverage.sh opted in ........ 1   (probe's -race+cover run)
#   green, legacy coverage.sh ........... 2   (probe's -race run + coverage.sh's own)
#   red -race run, opted in or legacy ... 3   (race run + plain run for `tests` + coverage.sh's own)
# plus, on any path, one plain run of the race-tag-divergent packages if there
# are any. The red path pays for being exact: `tests` keeps its no-detector
# meaning (a race alone must not redden it), and coverage is measured by an
# unmodified run.
#
# NOT the same measurement as a plain run: coverage under -race is taken in
# atomic mode (measured 90.91% vs 90.79% on a real service, inside the 2-point
# slack the per-package floors carry), and files behind a `race` build tag
# compile differently. Those are properties of asking for the race verdict, not
# of this design.
gl() { env GOFLAGS= go list "$@"; }
cov_out=""; cov_rc=0; cov_tmp_profile=""
cov_optin=0; cov_pkgs=""; cov_pk_rc=0; cov_why=""
# The module's own packages, plain build: the vocabulary a coverpkg answer may use.
mod_path=$(gl -m 2>/dev/null | head -1)
mod_pkgs=$(gl ./... 2>/dev/null)
if [[ -x scripts/coverage.sh ]] && grep -qE '^# coverage-script-api: 2[[:space:]]*$' scripts/coverage.sh; then
  # A portable timeout (macOS ships no `timeout`) that kills the script's whole
  # PROCESS GROUP: killing only the script would orphan a `go test` it started,
  # which keeps the pipe open (so the probe still waits) and keeps burning CPU.
  cov_pkgs=$(env -u COVERAGE_PROFILE GOFLAGS= perl -e '
    my $t = shift; my $pid = fork; die "fork: $!" unless defined $pid;
    if (!$pid) { setpgrp(0, 0); exec @ARGV; exit 127 }
    $SIG{ALRM} = sub { kill "KILL", -$pid; exit 124 }; alarm $t;
    waitpid($pid, 0); exit(($? & 127) ? 128 + ($? & 127) : $? >> 8)
  ' "${PROBE_COVERPKG_TIMEOUT:-120}" ./scripts/coverage.sh --print-coverpkg 2>/dev/null); cov_pk_rc=$?
  if (( cov_pk_rc != 0 )); then
    cov_why="--print-coverpkg exited $cov_pk_rc"
  elif [[ -z "$cov_pkgs" || "$cov_pkgs" == *$'\n'* ]]; then
    cov_why="--print-coverpkg did not answer with exactly one line"
  else
    # Every comma-separated item must be one of this module's packages, or a
    # `/...` pattern (`./x/...` or `<module>/x/...`) that matches at least one of
    # them. It goes to go test as ONE argument, so it cannot smuggle a flag; this
    # check is about whether the script implements the api at all.
    while IFS= read -r _cp; do
      grep -qxF -- "$_cp" <<<"$mod_pkgs" && continue
      if [[ -n "$mod_path" && "$_cp" == */... ]]; then
        _pre="${_cp%/...}"; [[ "$_pre" == . ]] && _pre="$mod_path"; [[ "$_pre" == ./* ]] && _pre="$mod_path/${_pre#./}"
        awk -v p="$_pre" '$0 == p || index($0, p "/") == 1 { f = 1 } END { exit !f }' <<<"$mod_pkgs" && continue
      fi
      cov_why="--print-coverpkg named '$(cut -c1-60 <<<"$_cp")', not a package of this module"; break
    done < <(tr ',' '\n' <<<"$cov_pkgs")
  fi
  if [[ -z "$cov_why" ]]; then cov_optin=1; else cov_pkgs=""; fi
fi
suite_flags=(-race -count=1)
if (( cov_optin )); then
  cov_tmp_profile=$(mktemp "${TMPDIR:-/tmp}/verify-standard.XXXXXX")
  suite_flags+=("-coverpkg=$cov_pkgs" "-coverprofile=$cov_tmp_profile")
fi
suite_out=$(env GOFLAGS= go test ./... ${suite_flags[@]+"${suite_flags[@]}"} 2>&1); suite_rc=$?

# Positive evidence, not just an exit code: every package that HAS test files
# must have printed `ok`. A package whose tests were filtered out, never ran or
# printed nothing is "not certified", which is a FAIL here, never a PASS.
_tf='{{if or .TestGoFiles .XTestGoFiles}}{{.ImportPath}}{{end}}'
_ff='{{.ImportPath}} {{.GoFiles}} {{.TestGoFiles}} {{.XTestGoFiles}}'
suite_list_rc=0
suite_want=$(gl -race -f "$_tf" ./... 2>/dev/null) || suite_list_rc=1
plain_want=$(gl -f "$_tf" ./... 2>/dev/null) || suite_list_rc=1
files_race=$(gl -race -f "$_ff" ./... 2>/dev/null) || suite_list_rc=1
files_plain=$(gl -f "$_ff" ./... 2>/dev/null) || suite_list_rc=1
# packages whose compiled files differ between the two builds, that have tests plain
race_divergent=$(comm -3 <(sort -u <<<"$files_plain") <(sort -u <<<"$files_race") | awk 'NF {print $1}' | sort -u)
plain_extra=$(comm -12 <(sed '/^$/d' <<<"$race_divergent") <(sed '/^$/d' <<<"$plain_want" | sort -u))
suite_ok=$(awk '$1=="ok"{print $2}' <<<"$suite_out" | sort -u)
suite_missing=$(comm -23 <(sort -u <<<"$suite_want" | sed '/^$/d') <(printf '%s\n' "$suite_ok"))
suite_ok_n=$(grep -c '^ok' <<<"$suite_out")
suite_certified=0
if (( suite_rc == 0 && suite_list_rc == 0 )) && [[ -z "$suite_missing" ]]; then suite_certified=1; fi

# race_diagnose <output>: why a red suite is red. Capture the output.
# "race suite failed" names nothing -- not the test, not the package, not
# whether it was a DATA RACE at all -- so the row sent the reader back to re-run
# the suite themselves, and an INTERMITTENT failure may not reproduce on that
# re-run. Evidence you have to regenerate is evidence you may not get.
race_diagnose() {
  local o="$1" race_ev race_name race_assert race_why race_pkg race_cause
  # The test NAME and the ASSERTION, not one or the other. Reporting only
  # `--- FAIL: TestX` sends the reader to re-run it for the message -- and for
  # an intermittent failure that re-run may come back clean, which is the whole
  # reason this row captures output at all. Measured: a red race row named
  # TestVenueView_LosingAVenueNeverMovesTheDemand and dropped
  # "InQuorum=1, want 3", the number that identified the mechanism.
  race_name=$(grep -m1 -E '^--- FAIL: [A-Za-z0-9_/]+' <<<"$o")
  race_assert=$(grep -m1 -E '^[[:space:]]+[^[:space:]]+\.go:[0-9]+:' <<<"$o")
  race_why=$(grep -m1 -E '^[[:space:]]*(WARNING: DATA RACE)' <<<"$o")
  # name + the LAST assertion of the block (the t.Fatalf, not a leading t.Logf)
  # come from the one shared helper; the first-match pick above is the fallback.
  race_ev=$(go_fail_evidence "$o")
  [[ -z "$race_why" && "$race_ev" == *"--- FAIL:"* ]] && race_why="$race_ev"
  [[ -z "$race_why" ]] && race_why="$(printf '%s%s' "${race_name}" "${race_assert:+ -- $(printf '%s' "$race_assert" | sed 's/^[[:space:]]*//')}")"
  # A failure that is not a test failure at all names its cause on a line of
  # its own ("go: -race requires cgo", "-covermode must be atomic ... -race").
  race_cause=$(grep -m1 -E 'requires cgo|-covermode must be|^go: ' <<<"$o")
  [[ -z "$race_why" ]] && race_why="$race_cause"
  [[ -z "$race_why" ]] && race_why=$(grep -m1 -E '^FAIL' <<<"$o")
  race_pkg=$(grep -m1 -E '^FAIL[[:space:]]+[^[:space:]]+' <<<"$o" | awk '{print $2}')
  printf '%s%s' "${race_why:-race suite failed}" "${race_pkg:+ (in $race_pkg)}"
}

if (( suite_certified )); then
  row "race" PASS "race detector clean (probe-owned -race run${cov_pkgs:+, coverage profile captured})"
  # tests: the -race run covers every package whose files are the same in both
  # builds; the divergent ones are run plain, and must pass there too.
  # (Packages whose files are identical in both builds are in the race build's
  # expected set too, so the certification above already holds an ok line for
  # each of them; only the divergent ones need a run of their own.)
  n_extra=$(grep -c . <<<"$plain_extra"); n_extra=${n_extra:-0}
  extra_rc=0; extra_out=""; extra_missing=""
  if (( n_extra > 0 )); then
    # shellcheck disable=SC2046  # one argument per package is the point
    extra_out=$(env GOFLAGS= go test -count=1 $(printf '%s\n' "$plain_extra") 2>&1); extra_rc=$?
    extra_missing=$(comm -23 <(printf '%s\n' "$plain_extra") <(awk '$1=="ok"{print $2}' <<<"$extra_out" | sort -u))
  fi
  if (( extra_rc != 0 )); then
    row "tests" FAIL "red WITHOUT the race tag (its files differ under -race, so the -race run could not stand for it): $(race_diagnose "$extra_out")"
  elif [[ -n "$extra_missing" ]]; then
    row "tests" FAIL "plain run of race-tag-divergent package(s) printed no ok line: $(head -3 <<<"$extra_missing" | paste -sd' ' -)"
  else
    row "tests" PASS "${suite_ok_n} packages ok (probe-owned -race run)$( (( n_extra > 0 )) && printf '; %s package(s) also run without the race tag' "$n_extra")"
  fi
else
  if (( suite_rc == 0 )); then
    if (( suite_list_rc != 0 )); then
      row "race" FAIL "suite exited 0 but 'go list' could not enumerate the packages, so nothing is certified"
    else
      row "race" FAIL "suite exited 0 but $(grep -c . <<<"$suite_missing") package(s) with tests printed no ok line, so not certified: $(head -3 <<<"$suite_missing" | paste -sd' ' -)"
    fi
  else
    row "race" FAIL "$(race_diagnose "$suite_out") (probe-owned -race run)"
  fi
  # `tests` keeps its no-detector meaning: a race alone must not redden it.
  if out=$(env GOFLAGS= go test ./... -count=1 2>&1); then
    row "tests" PASS "$(grep -c '^ok' <<<"$out") packages ok"
  else row "tests" FAIL "$(grep -m1 -E 'FAIL|panic' <<<"$out")"; fi
fi

# Coverage: evaluate the profile the probe captured, only if it is trustworthy.
# Every other path removes an inherited COVERAGE_PROFILE, so the script measures.
if [[ -x scripts/coverage.sh ]]; then
  if (( suite_certified )) && [[ -n "$cov_tmp_profile" && -s "$cov_tmp_profile" ]]; then
    cov_out=$(env GOFLAGS= COVERAGE_PROFILE="$cov_tmp_profile" ./scripts/coverage.sh 2>&1); cov_rc=$?
  else
    cov_out=$(env -u COVERAGE_PROFILE GOFLAGS= ./scripts/coverage.sh 2>&1); cov_rc=$?
  fi
fi
[[ -n "$cov_tmp_profile" ]] && rm -f "$cov_tmp_profile"

# --- 2. coverage + per-package ratchet (measured, not claimed) ---------------
if [[ -x scripts/coverage.sh ]]; then
  out="$cov_out"
  if (( cov_rc == 0 )); then
    row "coverage" PASS "$(grep -oE 'TOTAL COVERAGE: [0-9.]+%' <<<"$out" | head -1)"
  else
    # coverage.sh fails FOUR ways and this branch used to assume one.
    #
    # It reported "$viol floor violation(s): <list>" unconditionally, so when
    # the failure was anything else -- the TOTAL below threshold, a floor
    # naming a package that no longer exists, or the test run itself dying --
    # viol was 0, the list grep matched nothing, and the row rendered exactly
    #
    #     coverage  FAIL  0 floor violation(s):
    #
    # An evidence-free FAIL is the worst output a probe can produce: it names
    # no defect, so the only available "fix" is to soften the probe. Same
    # defect the govulncheck row was already repaired for, and the real cause
    # was sitting in $out the whole time, captured and unused. Reproduced with
    # COVERAGE_MIN=99.9.
    #
    # `| head -1` + `${viol:-0}`: grep -c prints 0 AND exits non-zero on zero
    # matches, so the count needs the same guard the other counting rows in
    # this file carry.
    viol=$(grep -cE 'below its floor' <<<"$out" | head -1); viol=${viol:-0}
    if (( viol > 0 )); then
      row "coverage" FAIL "$viol floor violation(s): $(grep -oE '[a-z/]+ is [0-9.]+%, below its floor of [0-9.]+%' <<<"$out" | paste -sd' ; ' -)"
    elif below=$(grep -m1 -oE 'coverage [0-9.]+% is below [0-9.]+%' <<<"$out"); then
      row "coverage" FAIL "$below"
    elif missing=$(grep -m1 -oE "package '[^']+' has a floor [^,]*but no measured coverage" <<<"$out"); then
      row "coverage" FAIL "$missing (renamed or removed package? update scripts/coverage-floors.txt)"
    else
      # A gate that did not COMPLETE is an unproven gate, not a clean one,
      # so the row has to carry whatever evidence exists. Prefer a real
      # file:line diagnostic -- go test ends a build failure with a bare
      # "FAIL", so "the last non-noise line" alone reported exactly that and
      # was barely better than the empty evidence this branch replaced.
      detail=$(grep -m1 -E '^[^[:space:]]+\.go:[0-9]+:' <<<"$out")
      [[ -n "$detail" ]] || detail=$(grep -vE '^(ok|---|FAIL$|[[:space:]]*$)' <<<"$out" | tail -1)
      row "coverage" FAIL "coverage gate did not complete: $(cut -c1-110 <<<"${detail:-<no output captured>}")"
    fi
  fi

  # The ratchet verdict is decided ONCE, on the captured output, OUTSIDE the
  # success/failure split above.
  #
  # It used to live inside the success branch only, so a repo whose GLOBAL
  # floor failed emitted no coverage-ratchet row at all -- the summary counted
  # it in neither PASS, FAIL nor NA, and it surfaced as "not probed", which
  # reads like a probe gap rather than the gate it actually is. Compounded by
  # coverage.sh exiting before its own ratchet (fixed 2026-09-21), the
  # per-package gate was invisible on exactly the repos that needed it: the
  # ones already under their global floor.
  #
  # Two independent defects, same symptom, and neither one alone explains it --
  # fixing only the script leaves this row silent, fixing only this row reports
  # on a ratchet that never ran.
  if grep -q "ratchet: all packages at/above" <<<"$out"; then
    row "coverage-ratchet" PASS "per-package floors enforced"
  elif rviol=$(grep -m1 -oE "[a-z/._-]+ is [0-9.]+%, below its floor of [0-9.]+%" <<<"$out"); then
    row "coverage-ratchet" FAIL "$rviol"
  elif rungated=$(grep -m1 -oE "package '[^']+' has measured coverage but NO floor" <<<"$out"); then
    row "coverage-ratchet" FAIL "$rungated -- an ungated package is not a passing one"
  elif grep -q "ratchet: SKIPPED" <<<"$out"; then
    # Nothing to check is not the same as nothing wrong: the zero-inputs rule
    # this file applies everywhere else says an empty denominator FAILS.
    row "coverage-ratchet" FAIL "no floors file -- the ratchet had nothing to check, which is not the same as nothing wrong"
  else
    # Reached when coverage.sh emitted no ratchet verdict at all -- an older
    # copy that still exits before its ratchet, or one edited to drop it.
    row "coverage-ratchet" FAIL "no per-package ratchet in the gate"
  fi
else
  # Both rows, not just the first: leaving coverage-ratchet unemitted here is
  # the same "not probed" hole this section just closed above -- a dimension
  # that counts in neither PASS, FAIL nor NA reads as a probe gap rather than
  # as the missing gate it is.
  row "coverage" FAIL "no scripts/coverage.sh"
  row "coverage-ratchet" FAIL "no scripts/coverage.sh, so no per-package ratchet either"
fi

fi   # @shard-end
# tests/prod LOC ratio — recorded, never a gate
# -exec ... + rather than `| xargs`: a path containing a space or newline makes
# xargs split it into pieces that are not files, and wc counts the wrong set. The
# row is informational, never a gate, but a recorded number that is quietly wrong
# is still wrong. Flagged SC2038, fixed 2026-08-30.
prod=$(find . -name '*.go' -not -name '*_test.go' ${PROBE_FIND_EXCLUDES[@]+"${PROBE_FIND_EXCLUDES[@]}"} -exec wc -l {} + 2>/dev/null | tail -1 | awk '{print $1}')
tst=$(find . -name '*_test.go' ${PROBE_FIND_EXCLUDES[@]+"${PROBE_FIND_EXCLUDES[@]}"} -exec wc -l {} + 2>/dev/null | tail -1 | awk '{print $1}')
# N/A, not PASS, when there is nothing to measure. Found by disabling the
# language guard above and running against a C++ repo: this row printed
# `PASS test/prod = 0.00` because it counts *.go and found none -- a PASS over
# zero measured lines, which is the pass-by-absence shape the guard exists to
# refuse, sitting inside the probe.
if [[ -z "$prod" || "$prod" == 0 ]]; then
  row "loc-ratio (informational)" NA "no non-test Go source measured — nothing to ratio"
else
  row "loc-ratio (informational)" PASS "test/prod = $(awk -v t="$tst" -v p="$prod" 'BEGIN{printf "%.2f", t/p}') ($tst/$prod)"
fi

# --- 3. lint + fitness functions --------------------------------------------
# Gated to `static` (see SHARDING): ~10 s warm, minutes cold, and no later
# row reads anything it defines.
if shard_run static; then   # @shard-begin static
if have golangci-lint || [[ -x "$(gobin)/golangci-lint" ]]; then
  # The output is CAPTURED, not discarded: a lint FAIL that names no issue sends
  # the reader to re-run the linter to find out what is wrong (and a cache or
  # environment fault looks identical to a finding without the first lines).
  if lint_out=$(PATH="$(gobin):$PATH" golangci-lint run --timeout=5m 2>&1); then
    row "lint" PASS "0 issues"
  else
    lint_first=$(grep -E '\.go:[0-9]+:[0-9]+:' <<<"$lint_out" | head -3 | cut -c1-120 | paste -sd';' -)
    [[ -n "$lint_first" ]] || lint_first=$(grep -vE '^(level=|[[:space:]]*$)' <<<"$lint_out" | tail -1 | cut -c1-140)
    row "lint" FAIL "golangci-lint reported issues: ${lint_first:-<no output captured>}"
  fi
else row "lint" FAIL "golangci-lint not installed"; fi
fi   # @shard-end

# The suite's DIRECTORY was hardcoded to internal/architecture, which is
# binance-marketdata's name for it, not the standard's. bitgo-marketdata calls
# the same suite internal/arch: the `||` fallback found its tests, then
# `go test ./internal/architecture/...` failed on a path that does not exist,
# and the row reported "architecture test red" for a suite that is green. A
# probe that hardcodes one repo's layout reports the FLEET's other repos as
# broken -- and a red row nobody can reproduce locally is how a gate loses its
# audience. Locate the package that holds the fitness tests instead.
# Locate it by NAME first. A keyword sweep alone is far too loose: matching
# /forbidden|ImportsOnly/ across every _test.go picked
# internal/adapter/out/bitgooracle in bitgo-marketdata, because the word
# "forbidden" appears in an error-message assertion there -- so the row would
# have run the wrong package and called it the fitness suite. Measured before
# claiming the fix.
# Gated to `static` (see SHARDING): it runs a go test, and no later row reads
# anything it defines.
if shard_run static; then   # @shard-begin static
fitness_dir=""
for _cand in internal/architecture internal/arch internal/fitness architecture arch; do
  if ls "$_cand"/*_test.go >/dev/null 2>&1; then fitness_dir="./$_cand"; break; fi
done
# Fallback keyed on what a fitness test DOES -- walk the import graph -- rather
# than on words that appear in ordinary assertions.
if [[ -z "$fitness_dir" ]]; then
  fitness_dir=$(grep -rlE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'go/parser|go/ast|tools/go/packages' --include='*_test.go' . 2>/dev/null \
                | xargs -I{} dirname {} 2>/dev/null | sort -u | head -1)
fi
if [[ -n "$fitness_dir" ]]; then
  if go test "$fitness_dir/..." -count=1 >/dev/null 2>&1; then
    empty=$(grep -A3 'wallClockAllowlist = map\[string\]bool{' "$fitness_dir"/*_test.go 2>/dev/null | grep -c '"' || true)
    row "fitness-functions" PASS "fitness suite green in ${fitness_dir#./}; wall-clock allowlist entries: $empty"
  else row "fitness-functions" FAIL "fitness suite in ${fitness_dir#./} is RED"; fi
else
  # Deliberately NOT widened to accept a shell script. kraken-marketdata and
  # okx-marketdata both carry scripts/check-architecture.sh wired into their
  # cheap gate, and that IS a fitness function -- but "a file with that name
  # exists" is the citation-vs-tombstone trap this standard exists to refuse,
  # and this row's contract is a suite the probe can RUN and read a verdict
  # from. So it stays FAIL and says exactly what it looked for, rather than
  # turning green on a filename.
  _shell_fitness=$(ls scripts/check-architecture.sh scripts/check-arch.sh 2>/dev/null | head -1)
  if [[ -n "$_shell_fitness" ]]; then
    row "fitness-functions" FAIL "no Go fitness suite in internal/{architecture,arch,fitness}; $_shell_fitness exists but this row does not certify a script by its name"
  else
    row "fitness-functions" FAIL "no architecture/fitness test found anywhere in the tree"
  fi
fi
fi   # @shard-end

# --- domain boundaries (DOMA) ------------------------------------------------
#
# tier-policy: `domain_boundaries.role_matches_topology: required_if_declared`.
# Fourth key off policy-coverage's known-unscored work list, and the one with no
# demo -- the mechanism came from the DOMA layer itself (_shared/
# domain-boundaries.md), which shipped with a registry, a topology format and a
# vocabulary, and no gate. A layer nobody scores is documentation.
#
# OPT-IN BY CONSTRUCTION. `owning_domain` is commented out in the shipped
# production.yaml, because a single-service org has no topology and inventing
# one for it would be the framework answering a question only the org can. Not
# declared is therefore NA, never a pass-by-default.
#
# UNRESOLVABLE IS ALSO NA, AND THE POLICY SAYS SO: `cross_repo_confirmation:
# unverified_cross_repo_if_unresolvable`. The topology is org-specific data that
# lives OUTSIDE any one repo (gitignored, copied from the example), so a repo
# that declares a domain on a machine without the topology cannot be checked --
# and "cannot check" must not read the same as "checked and fine". It gets its
# own message.
#
# Injected, never hardcoded, for the reason the sbom row was fixed on
# 2026-08-27: a path baked in here would describe one org's layout and quietly
# fail every other.
_dom_decl=$(grep -oE '^[[:space:]]*owning_domain:[[:space:]]*[A-Za-z0-9_-]+' "$SPEC" 2>/dev/null | awk '{print $2}' | head -1)
_dom_role=$(grep -oE '^[[:space:]]*domain_role:[[:space:]]*[A-Za-z_]+' "$SPEC" 2>/dev/null | awk '{print $2}' | head -1)
_topology="${PROD_DOMAIN_TOPOLOGY:-}"
if [[ -z "$_topology" ]]; then
  for _t in "_shared/domain-topology.yaml" \
            "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/prod-new/references/domain-topology.yaml" \
            "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/prod-spec/references/domain-topology.yaml"; do
    [[ -r "$_t" ]] && { _topology="$_t"; break; }
  done
fi

if [[ -z "$_dom_decl" ]]; then
  row "domain-boundaries:role_matches_topology" NA "no owning_domain declared in $SPEC -- the DOMA layer is opt-in, and a single-service repo has no topology to match against (see _shared/domain-boundaries.md)"
elif [[ -z "$_topology" ]]; then
  row "domain-boundaries:role_matches_topology" NA "declares owning_domain '$_dom_decl' but no domain-topology.yaml is resolvable here (set PROD_DOMAIN_TOPOLOGY) -- policy calls this unverified_cross_repo_if_unresolvable, which is NOT the same as verified"
elif ! command -v python3 >/dev/null 2>&1; then
  row "domain-boundaries:role_matches_topology" FAIL "python3 unavailable, so $_topology could not be parsed -- unparsed is not matched"
elif ! py_yaml_ok; then
  row "domain-boundaries:role_matches_topology" FAIL "$PYYAML_MISSING_MSG"
else
  _dom_out=$(python3 -c '
import sys, yaml
topo_path, dom, role = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    t = yaml.safe_load(open(topo_path).read()) or {}
except Exception as e:
    print("FAIL|%s is unparseable: %s" % (topo_path, str(e).replace("\n"," ")[:100])); raise SystemExit(0)
domains = (t.get("domains") or {}) if isinstance(t, dict) else {}
if not isinstance(domains, dict) or not domains:
    print("FAIL|%s declares no `domains:` mapping, so nothing can be matched against it" % topo_path); raise SystemExit(0)
if dom not in domains:
    print("FAIL|owning_domain %r is not a key in %s (known: %s) -- a domain the topology has never heard of" %
          (dom, topo_path, ", ".join(sorted(domains)[:6]))); raise SystemExit(0)
entry = domains.get(dom) or {}
want = entry.get("role") if isinstance(entry, dict) else None
if not want:
    print("FAIL|%s lists domain %r but assigns it no role, so role_matches_topology has nothing to match" % (topo_path, dom)); raise SystemExit(0)
if not role:
    print("FAIL|declares owning_domain %r but no domain_role; the topology says it is %r" % (dom, want)); raise SystemExit(0)
if role != want:
    print("FAIL|domain_role is %r but %s classes domain %r as %r -- the repo and the org disagree about what this service IS" % (role, topo_path, dom, want)); raise SystemExit(0)
print("PASS|owning_domain %r with role %r matches %s" % (dom, role, topo_path))
' "$_topology" "$_dom_decl" "${_dom_role:-}" 2>&1)
  case "${_dom_out%%|*}" in
    PASS) row "domain-boundaries:role_matches_topology" PASS "${_dom_out#*|}" ;;
    FAIL) row "domain-boundaries:role_matches_topology" FAIL "${_dom_out#*|}" ;;
    *)    row "domain-boundaries:role_matches_topology" FAIL "the topology matcher produced no verdict: $(printf '%s' "$_dom_out" | head -1 | cut -c1-150)" ;;
  esac
fi

# THE PROBE'S OWN FITNESS FUNCTION. `producer | grep -q PATTERN` under this
# file's `set -o pipefail` is the SIGPIPE race documented on the
# artifact-provenance and runbook-citations rows: -q exits at the first match,
# the producer takes SIGPIPE, and pipefail turns a MATCH into a FAIL. It cost
# clcsolutions/binance-marketdata a row that named a different set of
# declared-but-"missing" series on ~71% of runs.
#
# The rule lived only in a comment saying "do not reintroduce the pipe", and a
# comment is the weakest possible gate for a rule in a file that is VENDORED
# into every repo and edited mostly by agents -- it is how this defect survived
# being described correctly at least three times in this very file.
#
# `$PROBE_SELF`, NEVER `${BASH_SOURCE[0]}`. BASH_SOURCE is the raw invocation
# path and this row runs hundreds of lines AFTER `cd "$root"`, so with the
# documented `verify-standard.sh [repo-root]` usage it resolves against the
# TARGET repo: a two-repo fixture showed the row reporting PASS while the
# RUNNING probe carried the defect -- constructive proof of vacuity, on the one
# invocation this file's own header recommends. PROBE_SELF is absolute and
# computed before the cd. No fallback: if it is unset the row FAILS, because a
# self-check that cannot locate itself is not a check.
#
# WHAT THIS CATCHES, measured against a 24-case corpus: the plain pipe, inside
# `$(...)`, inside a function body, egrep/fgrep/zgrep/rg/ag, `--quiet` and any
# short flag containing q in any order, absolute paths, `command grep`, env-
# prefixed `LC_ALL=C grep -q`, no-space `a|grep -q`, tabs, and BOTH
# continuation shapes (trailing `\` and trailing `|`) including a `|` in
# column 0 -- logical lines are rejoined before matching, because an anchor
# that fits only the shape you happened to write is this file's own lesson.
#
# WHAT IT DOES NOT CATCH, stated so nobody reads more into a PASS than is
# there: indirection through a variable or alias (`G="grep -q"; ... | $G x`) is
# out of reach of static text matching; `grep PATTERN -q` with the flag after
# the pattern is not matched, because a pattern-position match would make this
# row fire on its own regex text; and other early-exit readers (`| head`,
# `| grep -m1`) are the same hazard class but are NOT covered here -- in this
# file they sit in `$(...)` value captures whose exit status is discarded.
#
# Second condition, same row: a GLOBAL `IFS=` assignment. The runbook-citations
# membership test joins with `"${declared_series[*]}"`, which uses the FIRST
# CHARACTER OF IFS, so a global IFS would make that row report declared series
# as missing again. Only standalone/exported assignments count: `local IFS=,`
# is the canonical safe array-join idiom and `IFS=$'\n' cmd` is scoped to its
# command -- forbidding those would be forbidding the correct fix.
#
# Line numbers are taken BEFORE comments are stripped. Numbering the stripped
# stream cited a line that does not exist (measured: real 2084 reported as 927)
# in a file whose header calls the dangling citation the defect it exists to
# refuse.
if [[ -n "${PROBE_SELF:-}" && -r "${PROBE_SELF:-}" ]]; then
  _nl=$'\001'
  _logical=$(grep -vE '^[[:space:]]*#' "$PROBE_SELF" | tr '\n' "$_nl" \
    | sed -e "s/\\\\${_nl}[[:space:]]*/ /g" -e "s/|${_nl}[[:space:]]*/| /g" | tr "$_nl" '\n')
  _greplike='(([A-Za-z_]+=[^[:space:]]*[[:space:]]+)*(command[[:space:]]+)?([^[:space:]|]*/)?(grep|egrep|fgrep|zgrep|rg|ag))'
  _quietfl='([[:space:]]+-[A-Za-z]*)*[[:space:]]+(-[A-Za-z]*q[A-Za-z]*|--quiet)([[:space:]]|$)'
  _pipegrep=$(printf '%s\n' "$_logical" | grep -E "(^|[^|])\|[[:space:]]*${_greplike}${_quietfl}" || true)
  _globalifs=$(grep -n '' "$PROBE_SELF" | grep -vE '^[0-9]+:[[:space:]]*#' \
    | grep -E '^[0-9]+:[[:space:]]*(export[[:space:]]+)?IFS=[^[:space:];]*[[:space:]]*(;|$)' || true)
  if [[ -n "$_pipegrep" ]]; then
    row "probe-self:no-pipe-into-grep-q" FAIL "this probe pipes a producer into a quiet grep -- the SIGPIPE-under-pipefail race that reports a MATCH as a FAIL: ${_pipegrep//$'\n'/; }"
  elif [[ -n "$_globalifs" ]]; then
    row "probe-self:no-pipe-into-grep-q" FAIL "this probe sets a global IFS, which changes the join in \"\${declared_series[*]}\" and breaks the runbook-citations membership test: ${_globalifs//$'\n'/; }"
  else
    row "probe-self:no-pipe-into-grep-q" PASS "no producer piped into a quiet grep; no global IFS assignment"
  fi
else
  row "probe-self:no-pipe-into-grep-q" FAIL "PROBE_SELF unset or unreadable, so this probe cannot check itself -- a self-check that cannot run is not a check"
fi

# --- registry-mode ratified invariants ---------------------------------------
# Some repos (falcon-xyz-perps-service) keep each ratified test INSIDE its own
# package -- it needs that package's helpers -- and register it in a TSV that a
# runner executes, instead of copying *_test.go into verification/ratified/.
# The probe used to read only the second layout, so such a repo got
# "invariants-ratified FAIL has no tests" and the three rows behind it reported
# "not probed", although every invariant ran green and was mutation-proven in
# its own CI. A registry is accepted as the SAME evidence, held to the SAME bar,
# and cannot be a way round it:
#   - a row naming a test that does not exist in its package           -> BAD
#   - a row whose test does not RUN and PASS (skip / no-test / red)    -> BAD
#   - a row with no mutation, a patch that does not apply, or a
#     mutation the test survives (or that only breaks the build)       -> BAD
#   - a spec invariant id with no registry row                         -> FAIL
# Format (verification/ratified/invariants.tsv): `#` comments, then rows
#   id <TAB> package <TAB> test <TAB> tags|- <TAB> patch|- <TAB> lane(unit|db)
# Rows of lane `db` need a database: they run only when DATABASE_URL is set, and
# are NEVER mutation-proven here (a fresh database per row is the repo runner's
# job); every row not run or not proven is COUNTED and named in the evidence.
# Registry mode applies only when verification/ratified/ holds no *_test.go.
REG_TSV="${RATIFY_REGISTRY:-verification/ratified/invariants.tsv}"
REG_ROWS=0; REG_IDS=""; REG_BAD=""; REG_RAN=0; REG_PASS=0; REG_DB_SKIPPED=0
REG_ID_COUNT=0; REG_PROVEN=0; REG_PROVE_TOTAL=0; REG_PROVE_SKIPPED=0; REG_ARMED=""
registry_present() { [[ -f "$REG_TSV" ]]; }
# count_distinct_lines <text> -> number of distinct non-empty lines. printf '%s\n':
# the count must not depend on a later `sort -u` happening to terminate the last line.
count_distinct_lines() { printf '%s\n' "$1" | sed '/^$/d' | sort -u | wc -l | tr -d ' '; }
# The decision of the registry rows, lifted so the selftest drives it.
# registry_run_verdict <rows> <bad> <ran> <db_skipped> -> "OK" | "FAIL<TAB>reason"
registry_run_verdict() {
  if (( $1 == 0 )); then printf 'FAIL\tregistry %s has zero rows -- a list that registers nothing proves nothing\n' "$REG_TSV"
  elif [[ -n "$2" ]]; then printf 'FAIL\tregistry test(s) not green:%s\n' "$2"
  elif (( $3 == 0 )); then printf 'FAIL\t%s registered but none runnable here (%s db-lane need DATABASE_URL) -- nothing was executed\n' "$1" "$4"
  else printf 'OK\n'; fi
}
# registry_skip_note <db_skipped> -> evidence text that says WHY rows were not run
# (the skip happens only when DATABASE_URL is unset, so 0 skipped means they ran).
registry_skip_note() {
  if (( $1 > 0 )); then printf '%s db-lane row(s) NOT run: DATABASE_URL unset' "$1"
  else printf 'no db-lane row skipped (DATABASE_URL set or no db-lane rows)'; fi
}
# registry_spec_ids <spec> -> the invariant ids under `invariants:`, one per line
registry_spec_ids() {
  sed -n '/^invariants:/,/^[a-z_]*:/p' "$1" 2>/dev/null \
    | grep -oE '^[[:space:]]*-[[:space:]]+id:[[:space:]]*["'"'"']?[A-Za-z0-9_.-]+' | sed -E "s/.*id:[[:space:]]*[\"']?//"
}
# registry_inv_count <spec> -> the ratified-invariant count. When the ids can be
# read THEY are the count: the dash-line count also counts sub-lists nested in an entry.
registry_inv_count() {
  local n ids
  n=$(grep -cE '^[[:space:]]*-[[:space:]]' <(sed -n '/^invariants:/,/^[a-z_]*:/p' "$1" 2>/dev/null) 2>/dev/null | head -1)
  n=${n:-0}
  ids=$(registry_spec_ids "$1")
  if [[ -n "$ids" ]]; then n=$(printf '%s\n' "$ids" | wc -l | tr -d ' '); fi
  printf '%s' "$n"
}
# ratification_pkgs_verdict <pkgs> <inv> <unbacked-ids> -> PASS | FAIL
ratification_pkgs_verdict() {
  if (( $1 > 0 && $1 >= $2 )) && [[ -z "$3" ]]; then echo PASS; else echo FAIL; fi
}
# registry_cites_verdict <rows> <bad> -> OK | FAIL<TAB>reason
registry_cites_verdict() {
  if (( $1 == 0 )); then printf 'FAIL\tregistry %s has zero rows -- the citation is what makes the registry evidence\n' "$REG_TSV"
  elif [[ -n "$2" ]]; then printf 'FAIL\tregistry cites test(s)/patch(es) that do not exist:%s\n' "$2"
  else printf 'OK\n'; fi
}
registry_rows() {   # US-separated so empty fields survive `read`
  awk -F'\t' -v OFS='\037' '/^[[:space:]]*#/ || $1 == "" {next}
    {l=$6; if (l == "" || l == "-") l="unit"; print $1,$2,$3,$4,$5,l}' "$REG_TSV"
}
registry_patch_path() {   # <patch>
  local p="$1"
  [[ "$p" == /* ]] && { printf '%s' "$p"; return; }
  printf '%s/%s' "${RATIFY_MUTATIONS_DIR:-$(dirname "$REG_TSV")/mutations}" "$p"
}
registry_tree_hash() { { git diff -- .; git diff --cached -- .; } | shasum | cut -d' ' -f1; }
registry_cite() {   # existence of every cited test and named patch
  REG_ROWS=0; REG_IDS=""; REG_BAD=""
  local id pkg test tags patch lane
  while IFS=$'\037' read -r id pkg test tags patch lane; do
    REG_ROWS=$((REG_ROWS+1)); REG_IDS+="$id"$'\n'
    case "$lane" in unit|db) ;; *) REG_BAD+=" $id/$test:unknown-lane"; continue ;; esac
    if ! grep -qE "^func[[:space:]]+${test}\(" "$pkg"/*_test.go 2>/dev/null; then
      REG_BAD+=" $id/$test:no-such-test-in-$pkg"
    fi
    if [[ -n "$patch" && "$patch" != "-" && ! -f "$(registry_patch_path "$patch")" ]]; then
      REG_BAD+=" $id/$test:patch-missing($patch)"
    fi
  done < <(registry_rows)
  REG_IDS=$(printf '%s' "$REG_IDS" | sed '/^$/d' | sort -u)
  # `printf '%s\n'`: without the trailing newline `wc -l` undercounts the last id
  # (14 ids read as 13 -- measured on falcon-xyz-perps-service).
  REG_ID_COUNT=$(count_distinct_lines "$REG_IDS")
}
registry_run() {   # every runnable row must run and PASS
  REG_ROWS=0; REG_BAD=""; REG_RAN=0; REG_PASS=0; REG_DB_SKIPPED=0
  local id pkg test tags patch lane out rc targs
  while IFS=$'\037' read -r id pkg test tags patch lane; do
    REG_ROWS=$((REG_ROWS+1))
    case "$lane" in unit|db) ;; *) REG_BAD+=" $id/$test:unknown-lane"; continue ;; esac
    if [[ "$lane" == db && -z "${DATABASE_URL:-}" ]]; then REG_DB_SKIPPED=$((REG_DB_SKIPPED+1)); continue; fi
    targs=(); [[ -n "$tags" && "$tags" != "-" ]] && targs=(-tags "$tags")
    out=$(go test ${targs[@]+"${targs[@]}"} -count=1 -v -run "^${test}\$" "$pkg" 2>&1); rc=$?
    REG_RAN=$((REG_RAN+1))
    if (( rc == 0 )) && [[ "$out" == *"--- PASS: ${test} "* ]]; then REG_PASS=$((REG_PASS+1))
    else REG_BAD+=" $id/$test:did-not-run-green"; fi
  done < <(registry_rows)
}
registry_revert_armed() {
  [[ -n "${REG_ARMED:-}" ]] || return 0
  git apply -R --check "$REG_ARMED" 2>/dev/null && git apply -R "$REG_ARMED" 2>/dev/null
  REG_ARMED=""
}
registry_prove() {   # every unit row's mutation must turn ITS test red
  REG_BAD=""; REG_PROVEN=0; REG_PROVE_TOTAL=0; REG_PROVE_SKIPPED=0
  local id pkg test tags patch lane pf out targs before after verdict
  while IFS=$'\037' read -r id pkg test tags patch lane; do
    case "$lane" in unit|db) ;; *) REG_BAD+=" $id/$test:unknown-lane"; continue ;; esac
    if [[ "$lane" == db ]]; then REG_PROVE_SKIPPED=$((REG_PROVE_SKIPPED+1)); continue; fi
    REG_PROVE_TOTAL=$((REG_PROVE_TOTAL+1))
    if [[ -z "$patch" || "$patch" == "-" ]]; then REG_BAD+=" $id/$test:no-mutation-recorded"; continue; fi
    pf=$(registry_patch_path "$patch")
    if [[ ! -f "$pf" ]] || ! git apply --check "$pf" 2>/dev/null; then
      REG_BAD+=" $id/$test:patch-does-not-apply($patch)"; continue
    fi
    before=$(registry_tree_hash)
    REG_ARMED="$pf"
    git apply "$pf"
    targs=(); [[ -n "$tags" && "$tags" != "-" ]] && targs=(-tags "$tags")
    out=$(go test ${targs[@]+"${targs[@]}"} -v -run "^${test}\$" -count=1 "$pkg" 2>&1)
    registry_revert_armed
    after=$(registry_tree_hash)
    if [[ "$before" != "$after" ]]; then REG_BAD+=" $id/$test:REVERT-LEFT-TREE-CHANGED"; continue; fi
    verdict=$(classify_mutation_result "$out" "$test")
    case "$verdict" in
      DETECTED) REG_PROVEN=$((REG_PROVEN+1)) ;;
      *)        REG_BAD+=" $id/$test:$verdict" ;;
    esac
  done < <(registry_rows)
}

if shard_run dynamic; then   # @shard-begin dynamic
# --- 4. ratified invariants (exist AND run AND provably non-vacuous) --------
if ls verification/ratified/*_test.go >/dev/null 2>&1; then
  n=$(grep -h '^func Test' verification/ratified/*_test.go 2>/dev/null | wc -l | tr -d ' ')
  # The build tags the ratified tests DECLARE, taken from their own `//go:build`
  # lines. This used to be a bare `go test ./verification/...`, which is the
  # purest form of the defect this whole file exists to refuse: the ratified
  # tests carry `//go:build integration`, so an untagged run compiles NONE of
  # them, prints "[no test files]", and exits 0 -- and the row translated that
  # into "N test func(s) green". A gate reporting N green from a run that
  # compiled zero is worse than no gate: it is a gate that certifies its own
  # absence. Measured: exit 0, "verification/ratified [no test files]", row PASS.
  rat_tags=$(grep -h '^//go:build' verification/ratified/*_test.go 2>/dev/null \
    | sed 's|^//go:build||' | tr -c 'A-Za-z0-9_' ' ' \
    | tr ' ' '\n' | sed '/^$/d' | grep -vx 'ignore' | sort -u | tr '\n' ',' | sed 's/,$//')
  # -v and a count, because "exit 0" is not "the tests ran". The run must
  # produce exactly the N top-level PASS lines that N `func Test` promised;
  # anything less means a tag was missing or a test was filtered away, and that
  # is a FAIL rather than a quieter PASS.
  rat_out=$(go test ${rat_tags:+-tags="$rat_tags"} ./verification/ratified/ -count=1 -v 2>&1)
  rat_rc=$?
  rat_ran=$(printf '%s\n' "$rat_out" | grep -cE '^--- (PASS|FAIL): Test')
  rat_pass=$(printf '%s\n' "$rat_out" | grep -cE '^--- PASS: Test')
  if (( n == 0 )); then row "invariants-ratified" FAIL "verification/ratified/ has files but zero Test funcs"
  elif (( rat_ran != n )); then
    row "invariants-ratified" FAIL "$n ratified Test func(s) declared but only $rat_ran ran under -tags='$rat_tags' — a run that compiles none of them exits 0 and proves nothing"
  elif (( rat_rc == 0 && rat_pass == n )); then
    # Count from the SPEC, not from the directory listing. Counting `func Test`
    # in verification/ratified/ and calling the total "ratified" conflated
    # ratified invariants with ones still PENDING HUMAN RATIFICATION whose test
    # simply lives alongside them -- and then wrote that inflated number into
    # every evidence record. Ratification is a human act recorded in the spec;
    # a test file cannot confer it on itself.
    ratified_n=$(spec_seq_count invariants)
    pending_n=$(spec_seq_count invariants_pending_ratification)
    # A COUNT THAT COULD NOT BE COMPUTED IS NOT A COUNT. Until 2026-08-29 this
    # row printed PASS with an EMPTY $ratified_n -- spec_seq_count was defined
    # 700 lines BELOW this call, so bash had not created it yet, wrote
    # `command not found` to stderr, and the substitution returned "". The
    # evidence then read " ratified per production.yaml (+ pending ...)": a
    # number-shaped hole, in the row about ratified invariants, which is the
    # most load-bearing dimension in this file. The ordering is fixed above;
    # this guard is what stops the same shape returning by another route,
    # because the file's own rule is that a check which checked nothing must
    # FAIL rather than pass quietly.
    if ! [[ "$ratified_n" =~ ^[0-9]+$ && "$pending_n" =~ ^[0-9]+$ ]]; then
      row "invariants-ratified" FAIL "the ratified/pending counts could not be computed (got '$ratified_n'/'$pending_n') -- the tests may well be green, but this row cannot say how many invariants they cover, and a count-shaped hole is not evidence"
    else
    row "invariants-ratified" PASS "$ratified_n ratified per $SPEC (+$pending_n pending human ratification); $rat_pass/$n test func(s) ACTUALLY RAN green under -tags='$rat_tags'"
    fi
  else row "invariants-ratified" FAIL "ratified tests red"; fi
  # --- non-vacuity: EXECUTE the mutations, do not grep for the word ----------
  #
  # This row used to be `grep -qi "counterexample\|verified red\|mutation"` over
  # verification/ratified/ and .prod/ratify-queue/ -- a keyword search over prose
  # the change under review had just written. Any repo could satisfy the
  # standard's central claim by typing the word "mutation" in a comment. A
  # reviewer caught it, and they were right: it is the exact defect this whole
  # framework exists to name, sitting in the framework.
  #
  # Now each ratification package may carry an executable `non_vacuity_check`:
  # a file, an exact source string to replace, and the test that MUST go red
  # when it is. The probe applies it, runs that test, requires FAILURE, and
  # restores the file. Keyed by source text rather than line number, because the
  # prose evidence this replaces cited three line numbers that had all moved.
  nv_total=0; nv_proven=0; nv_missing=0; nv_broken=""
  # *.y*ml, matching the two sibling loops over this same directory (the
  # ratification-packages count and the citation loop). Globbing *.yaml here
  # meant a package written .yml was COUNTED by those two and never entered
  # nv_total -- the non-vacuity row reporting green over a set that silently
  # excluded it, which is the shape this row exists to prevent one level up.
  for pkg in "$RATIFY_QUEUE_DIR"/*.y*ml; do
    [[ -f "$pkg" ]] || continue
    # Counted HERE, before the parse. Counting after it meant a package the
    # extractor could not read never reached the denominator, so a directory of
    # unreadable packages produced "no ratification packages to check" rather
    # than naming what was wrong with each one -- the absence looking like an
    # empty directory instead of a failure.
    nv_total=$((nv_total+1))
    # Parsed as YAML, not with sed. The find/replace strings are Go SOURCE, so
    # they routinely contain quotes, backslashes and colons; a sed expression
    # delimited by single quotes silently mis-extracts a rune literal or an
    # apostrophe in a comment, and a mutation that is quietly wrong reports
    # find-string-gone rather than admitting it could not read the field.
    # Extracted with the stdlib only. An earlier version imported yaml and was
    # correct on a dev box and useless in CI, where PyYAML is not installed: the
    # parse returned nothing, every package reported no-executable-check, and
    # the row failed. It failed LOUDLY, which is the only reason this was a
    # ten-minute fix instead of a silent "0/4 verified" -- but a gate that needs
    # a dependency the runner lacks is a gate that does not run.
    #
    # The grammar here is fixed and tiny: five keys under one top-level block,
    # each a single-quoted or bare scalar. That is parseable without a library,
    # and unlike the sed version it handles the quotes and colons that Go source
    # is full of, because it strips exactly one layer of quoting rather than
    # pattern-matching the line.
    # The extractor's own failure is a DISTINCT outcome from "this package
    # declares nothing". Both used to arrive as four empty lines, so a parser
    # that could not run reported `no-executable-check` for four packages that
    # each declared a complete check -- sending the reader to inspect four
    # correct YAML files instead of to the interpreter error a few lines up in
    # the same log. Unverified is not a softer kind of verified, and WHY it is
    # unverified changes where you go next: no check is an authoring gap, a
    # broken parser is an environment gap.
    #
    # So the extractor prints PARSE-ERROR as its first line and exits non-zero
    # on any failure, and that is classified as its own reason.
    nv_fields=$(extract_pkg_fields "$pkg") || nv_fields="PARSE-ERROR"
    nv_reason=$(nv_package_reason "$pkg" "$nv_fields")
    if [[ -n "$nv_reason" ]]; then
      case "$nv_reason" in
        unparseable|no-executable-check) nv_missing=$((nv_missing+1)) ;;
      esac
      nv_broken="${nv_broken} $(basename "$pkg"):${nv_reason}"
      continue
    fi
    nv_reqtags=$(sed -n 5p <<<"$nv_fields")
    nv_file=$(sed -n 1p <<<"$nv_fields")
    nv_test=$(sed -n 2p <<<"$nv_fields")
    nv_find=$(sed -n 3p <<<"$nv_fields")
    nv_repl=$(sed -n 4p <<<"$nv_fields")
    cp "$nv_file" "${nv_file}.nvbak"
    FIND="$nv_find" REPL="$nv_repl" python3 -c 'import os,sys
path=sys.argv[1]; src=open(path).read()
open(path,"w").write(src.replace(os.environ["FIND"], os.environ["REPL"], 1))' "$nv_file"
    # A mutation must make the TEST fail, not the BUILD. `go test` exits
    # non-zero for both, so counting any non-zero as "detected" would let a
    # mutation that merely breaks compilation certify the invariant as
    # non-vacuous -- which is the same class of self-deception this row exists
    # to remove. Compile first, and treat a build break as a decayed mutation.
    # Scope the run to the package that OWNS the expect_red test, and test for
    # FAIL before ok. Both matter, and the second one bit: `./verification/...`
    # spans more than one package, so as soon as a sibling package gained tests
    # its own "ok" line matched first and every mutation was classified
    # STAYED-GREEN -- the probe reporting all four invariants as vacuous when
    # they were not. A classifier that reads a neighbour's verdict is the same
    # defect as a gate that reads a report instead of an effect.
    nv_pkg=./verification/ratified/
    [[ -d verification/ratified ]] || nv_pkg=./verification/...
    # -v so a SKIP is visible: without it a fully-skipped package prints only
    # "ok", which is indistinguishable from a mutation that went undetected.
    nv_tags=""
    [[ -n "${nv_reqtags:-}" ]] && nv_tags="-tags=${nv_reqtags}"
    # shellcheck disable=SC2086
    nv_out=$(go test $nv_tags -v "$nv_pkg" -run "^${nv_test}\$" -count=1 2>&1)
    # "$nv_test" is passed so a FAIL belonging to a SIBLING test cannot certify
    # this mutation as detected. Computed once: calling the classifier twice
    # risked the two calls disagreeing, and it is the verdict that goes in the
    # evidence string.
    nv_verdict=$(classify_mutation_result "$nv_out" "$nv_test")
    case "$nv_verdict" in
      DETECTED)              nv_proven=$((nv_proven+1)) ;;
      *)                     nv_broken="${nv_broken} ${nv_test}:${nv_verdict}" ;;
    esac
    mv "${nv_file}.nvbak" "$nv_file"
  done
  if (( nv_total == 0 )); then
    row "invariants-non-vacuity" FAIL "no ratification packages to check"
  elif [[ -n "$nv_broken" ]]; then
    row "invariants-non-vacuity" FAIL "mutation(s) not detected or decayed:${nv_broken}"
  else
    row "invariants-non-vacuity" PASS "$nv_proven/$nv_total mutations RE-VERIFIED red this run"
  fi
elif registry_present; then
  registry_run
  reg_rv=$(registry_run_verdict "$REG_ROWS" "$REG_BAD" "$REG_RAN" "$REG_DB_SKIPPED")
  if [[ "${reg_rv%%$'\t'*}" == FAIL ]]; then
    row "invariants-ratified" FAIL "${reg_rv#*$'\t'}"
  else
    ratified_n=$(spec_seq_count invariants)
    pending_n=$(spec_seq_count invariants_pending_ratification)
    if ! [[ "$ratified_n" =~ ^[0-9]+$ && "$pending_n" =~ ^[0-9]+$ ]]; then
      row "invariants-ratified" FAIL "the ratified/pending counts could not be computed (got '$ratified_n'/'$pending_n') -- the registry tests are green, but this row cannot say how many invariants they cover"
    else
      row "invariants-ratified" PASS "$ratified_n ratified per $SPEC (+$pending_n pending human ratification); $REG_PASS/$REG_ROWS registry test(s) ACTUALLY RAN green via $REG_TSV ($(registry_skip_note "$REG_DB_SKIPPED"))"
    fi
  fi
  registry_prove
  if (( REG_PROVE_TOTAL == 0 )); then
    row "invariants-non-vacuity" FAIL "no unit-lane registry row to mutate ($REG_PROVE_SKIPPED db-lane not provable here) -- nothing was proven non-vacuous"
  elif [[ -n "$REG_BAD" ]]; then
    row "invariants-non-vacuity" FAIL "mutation(s) not detected or decayed:${REG_BAD}"
  else
    row "invariants-non-vacuity" PASS "$REG_PROVEN/$REG_PROVE_TOTAL registry mutations RE-VERIFIED red this run ($REG_PROVE_SKIPPED db-lane row(s) NOT mutation-proven here)"
  fi
else row "invariants-ratified" FAIL "verification/ratified/ has no tests"; fi

fi   # @shard-end
# --- 5. properties + fuzz (each target actually executed) -------------------
# The CONDITION and the EVIDENCE must count the same thing. This used to pass
# on `func TestProperty` OR the bare word `adequacy` appearing in any test
# file, while the evidence string counted only `func TestProperty*` -- so a
# repo that deleted every property test but left the word "adequacy" in a
# comment PASSED, with the evidence reading "0 property tests present". A row
# whose own evidence says zero is a row that has stopped checking.
prop_n=$(grep -rho ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'func TestProperty[A-Za-z0-9_]*' --include='*_test.go' . 2>/dev/null | sort -u | wc -l | tr -d ' ')
prop_n=${prop_n:-0}
if (( prop_n > 0 )) && grep -rql ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'adequacy' --include='*_test.go' . >/dev/null 2>&1; then
  row "property-tests" PASS "$prop_n property test(s), with generator-adequacy assertion(s)"
elif (( prop_n > 0 )); then
  # A property test whose generator never produces the interesting shape
  # passes vacuously, which is why the standard asks for an explicit adequacy
  # assertion rather than trusting the generator.
  row "property-tests" FAIL "$prop_n property test(s) but no generator-adequacy assertion — an inadequate generator passes vacuously"
else row "property-tests" FAIL "no property tests found (the word 'adequacy' in a test file is not a property test)"; fi

# fuzz_test_files: the *_test.go files THIS module's `go test` can see. A bare
# `grep -r .` also read hidden directories (agent worktrees under .claude/, each
# with its own go.mod), nested modules, vendor/ and testdata/ -- targets that
# `go test -list` from the root never lists, so they landed in fuzz_notrun and
# reddened the row on any checkout that had a worktree inside it. Go itself
# ignores `.`/`_`-prefixed directories, testdata and vendor, and stops at a
# nested go.mod; so does this.
fuzz_test_files() {
  local nested=() tf nm
  nested=(); while IFS= read -r _l || [[ -n "$_l" ]]; do nested+=("$_l"); done < <(find . \( -name '.?*' -o -name '_*' -o -name vendor -o -name testdata \) -prune -o -name go.mod -print 2>/dev/null | grep -vx './go.mod' | sed 's|/go\.mod$||')
  while IFS= read -r tf; do
    for nm in ${nested[@]+"${nested[@]}"}; do [[ "$tf" == "$nm"/* ]] && continue 2; done
    printf '%s\n' "$tf"
  done < <(find . \( -name '.?*' -o -name '_*' -o -name vendor -o -name testdata \) -prune -o -name '*_test.go' -type f -print 2>/dev/null)
}
fuzz_files=(); while IFS= read -r _l || [[ -n "$_l" ]]; do fuzz_files+=("$_l"); done < <(fuzz_test_files)
fuzzes=()
if ((${#fuzz_files[@]})); then
  while IFS= read -r _l || [[ -n "$_l" ]]; do fuzzes+=("$_l"); done < <(grep -ho 'func \(Fuzz[A-Za-z0-9_]*\)' ${fuzz_files[@]+"${fuzz_files[@]}"} 2>/dev/null | sed 's/func //' | sort -u)
fi
if shard_run fuzzbench; then   # @shard-begin fuzzbench
# One entry per (package, target) PAIR. Two packages may each declare FuzzParse;
# resolving the name to its first file (`head -1`) fuzzed one of them and
# reported both as clean.
fuzz_pairs=()
for f in ${fuzzes[@]+"${fuzzes[@]}"}; do
  while IFS= read -r pkgdir; do
    [[ -n "$pkgdir" ]] && fuzz_pairs+=("$pkgdir $f")
  done < <(grep -l "func $f(" ${fuzz_files[@]+"${fuzz_files[@]}"} 2>/dev/null | xargs -n1 dirname 2>/dev/null | sort -u)
done
if ((${#fuzz_pairs[@]})); then
  bad=0; infra=0; ran=0; fuzz_notrun=(); fuzz_gated=()
  for pair in ${fuzz_pairs[@]+"${fuzz_pairs[@]}"}; do
    pkg=${pair% *}; f=${pair##* }
    # Discovery is a textual grep that ignores build tags, so a target can exist
    # in a file this lane never compiles. `go test -fuzz` on such a target prints
    # "no fuzz tests to fuzz" and EXITS 0 -- a pass without the work (reproduced
    # by two PR reviewers). So the toolchain must list it under the default tags
    # before it counts as something this row fuzzed.
    listed=$(go test -list "^$f\$" "$pkg" 2>&1)
    if ! grep -qx "$f" <<<"$listed"; then
      if grep -lE "^func $f\(" "$pkg"/*_test.go 2>/dev/null | xargs grep -lE '^//go:build' >/dev/null 2>&1; then
        fuzz_gated+=("$pkg:$f")   # declared behind a build tag: reported, never counted as fuzzed
      else
        fuzz_notrun+=("$pkg:$f")  # in the source text but not a test the toolchain sees
      fi
      continue
    fi
    fout=$(go test -run="^$f\$" -fuzz="^$f\$" -fuzztime=3s "$pkg" 2>&1); frc=$?
    if (( frc != 0 )); then
      fout=$(go test -run="^$f\$" -fuzz="^$f\$" -fuzztime=3s "$pkg" 2>&1); frc=$?
    fi
    if (( frc != 0 )); then
      if grep -q "setup failed" <<<"$fout"; then infra=$((infra+1)); else bad=$((bad+1)); fi
    elif grep -q 'no fuzz tests to fuzz' <<<"$fout" || ! grep -q 'fuzz: elapsed' <<<"$fout"; then
      # Exit 0 without go's `fuzz: elapsed` line, or with its "no fuzz tests"
      # warning, means the target was never fuzzed.
      bad=$((bad+1))
    else
      ran=$((ran+1))
    fi
  done
  nfz=${#fuzz_pairs[@]}
  gated_note=""; (( ${#fuzz_gated[@]} )) && gated_note="; ${#fuzz_gated[@]} tag-gated, NOT fuzzed in this lane: ${fuzz_gated[*]}"
  if (( ${#fuzz_notrun[@]} )); then
    row "fuzz" FAIL "${#fuzz_notrun[@]} target(s) declared in test source but not listed by the toolchain under the default tags (deleted, commented out, or inside a string?): ${fuzz_notrun[*]}${gated_note}"
  elif ((bad==0 && infra==0 && ran==0)); then
    row "fuzz" FAIL "$nfz target(s) found, none fuzzed in this lane${gated_note}"
  elif ((bad==0 && infra==0)); then row "fuzz" PASS "$ran target(s) (package, name) fuzzed 3s, 'fuzz: elapsed' seen for each${gated_note}"
  elif ((bad==0 && ran==0)); then
    # EVERY target bucketed as toolchain-infra means NOT ONE was fuzzed, and
    # the old branch reported that as "targets clean". Tolerating some
    # inconclusive runs is reasonable -- Go's fuzz cache genuinely contends
    # under parallel packages -- but tolerating ALL of them turns the row into
    # a report that the tool failed to start, printed as a pass.
    row "fuzz" FAIL "$nfz targets, ALL inconclusive: no target was actually fuzzed, so this row proves nothing${gated_note}"
  elif ((bad==0)); then row "fuzz" PASS "$ran target(s) fuzzed, $infra inconclusive (toolchain setup, not a finding)${gated_note}"
  else row "fuzz" FAIL "$bad of $nfz target(s) failed or never ran a fuzz iteration${gated_note}"; fi
else row "fuzz" FAIL "no fuzz targets"; fi
fi   # @shard-end

# --- 6. mutation baseline (artifact + freshness) ----------------------------
if ls .prod/mutation/baseline-*.md >/dev/null 2>&1; then
  row "mutation-baseline (TREND)" PASS "$(ls .prod/mutation/baseline-*.md | head -1)"
else row "mutation-baseline (TREND)" FAIL "no baseline artifact"; fi

# --- 7. scenarios matrix ----------------------------------------------------
if [[ -f .prod/failure-modes.md ]]; then
  # tested / N/A / blocked all anchored to the SECOND cell -- the status column
  # -- and matched case-insensitively, for the same reason. Only `blocked` was
  # fixed the first time round, which left its two neighbours matching the word
  # ANYWHERE on the line: the Totals table's own header
  # (`| Capability | Class | Tested | N/A | Blocked | Checklist size |`) counted
  # as an N/A row, so the probe reported N/A=16 while the matrix's own totals
  # said 15. `tested` came out right at 30 only because its alternation happened
  # to miss the header's capitalisation -- correct by luck. Fixing one of three
  # and leaving the others is how a gate ends up disagreeing with the very
  # document it scores.
  #
  # A third round on the same three lines, and the lesson is the same one: an
  # anchor that is exactly right for the shape you happened to look at.
  # Anchoring to the whole cell fixed the header-counts-as-a-row bug and then
  # rejected every REAL row, because the convention in this file is
  # `| timeout | tested (new) | ... |` -- a qualifier in parentheses after the
  # status word. Result: `tested=0`, and the row PASSED reporting it. So the
  # status word may be followed by an optional parenthetical, and nothing else.
  status_cell() { # status_cell <word-regex> -- count rows whose SECOND cell is that status
    grep -cE "^\|[^|]*\|[[:space:]]*\**${1}\**([[:space:]]*\([^)]*\))?[[:space:]]*\|" .prod/failure-modes.md || true
  }
  tested=$(status_cell '[Tt][Ee][Ss][Tt][Ee][Dd]')
  na=$(status_cell '[Nn]/?[Aa]')
  # Anchored to a whole STATUS CELL, not "the word appears anywhere on the
  # line". The substring form failed the build for any repo that added a
  # summary table to this file, because a header cell or a totals row
  # containing the word "blocked" counted as a blocked scenario. Note this is
  # Anchored to the SECOND cell -- the status column -- and case-INSENSITIVE.
  # Both halves are load-bearing and both were wrong. The old pattern matched
  # `blocked` in any cell of the row, so the summary table's own header
  # (`| Capability | Class | Tested | N/A | Blocked | ... |`) counted as a
  # blocked scenario; and it was case-SENSITIVE, so a row written
  # `| timeout | **BLOCKED** | ... |` -- the emphasis a human naturally reaches
  # for on the one row that matters -- was counted as zero. Measured in
  # marketdata: one genuinely blocked scenario (`Migrate` has no internal
  # timeout while its six siblings do), and the row reported `blocked=0` and
  # PASSED. A gate that reads only lower-case failure states is a gate that
  # passes whenever someone shouts.
  blocked=$(status_cell '[Bb][Ll][Oo][Cc][Kk][Ee][Dd]')
  if (( blocked > 0 )); then row "scenario-matrix" FAIL "$blocked checklist entries blocked (need production changes)"
  elif (( tested == 0 )); then
    # tested=0 is not a passing state, it is a broken parser. The previous
    # version printed exactly that and PASSED -- the failure mode this whole
    # standard exists to name, in the row that scores the scenario coverage.
    row "scenario-matrix" FAIL "tested=0 with N/A=$na -- a matrix whose every scenario is N/A means the status parser stopped matching, not that the work is done"
  else row "scenario-matrix" PASS "tested=$tested N/A=$na blocked=0"; fi
else row "scenario-matrix" FAIL "no .prod/failure-modes.md — denominator unknown"; fi

# --- 8. integration fidelity (a real-dependency lane exists AND runs) ------
# A real-dependency lane is one that talks to something OUTSIDE the process:
# a real socket, a container, or a live provider. The advisory `candidate` tag
# is NOT one — matching it was a false PASS in an earlier version of this probe.
# `[a-z_]*` stops at the first DIGIT, so `//go:build e2e` yielded the tag `e`.
# Every downstream use then looked for `-tags=e`, and the row named a tag that
# does not exist in the repo. Digits belong in the class: build tags are
# [A-Za-z0-9_.] and `e2e` is the single most common integration tag there is.
# `*` matches ZERO characters, so a constraint starting outside the class --
# `//go:build !unit` -- matched the bare `go:build ` prefix, awk emitted an
# EMPTY line, and `sort -u` sorts the empty string FIRST, so `head -1` took it
# and real_tag came back "". Widening the class fixed `e2e` and left that.
# `+` requires at least one character, so a negated leading constraint simply
# does not match instead of winning. Empty lines are dropped as well, because
# a guard that depends on one regex quantifier is a guard with one point of
# failure. NOTE, stated rather than hidden: `//go:build !unit && integration`
# still yields nothing -- the positive tag is not first. That is a narrower
# gap than "empty string wins" and it fails CLOSED (row not emitted), not open.
# Lifted into a FUNCTION so scripts/tests/non-vacuity-selftest.sh can source
# and assert it instead of restating it. A selftest that reimplements the logic
# tests the reimplementation -- this file already learned that with
# classify_mutation_result.
extract_real_tag() {   # extract_real_tag [dir] -> the chosen build tag, or empty
  grep -rhoE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'go:build [A-Za-z0-9_.]+' --include='*_test.go' "${1:-.}" 2>/dev/null | awk '{print $2}' \
    | grep -v '^$' | grep -vE '^(candidate|ignore)$' | sort -u | head -1
}
# EVERY real tag, one per line. extract_real_tag above keeps returning only the first (alphabetical)
# one because the selftest sources it on its own; the two rows below used to take that first tag
# as THE lane, so a repo with `dbisolation` and `integration` was scored on `dbisolation` alone and
# its integration lane was never run nor looked for in CI.
extract_real_tags() {   # extract_real_tags [dir] -> every tag of every derived lane (extract_real_lanes), sorted, one per line
  # Derived from the lanes so the two can never disagree: a file that requires `candidate` (advisory
  # lane), negated terms and static platform/toolchain terms contribute no tag (PS-10).
  extract_real_lanes "${1:-.}" | cut -f1 | tr ',' '\n' | sort -u
}
# LANES, not tags. A constraint `integration && acceptance && heldout` compiles ONLY when all
# three tags are set, so the lane is the SET {acceptance, heldout, integration}; running each
# conjunct as its own lane (`-tags=acceptance`) excludes every file of the package ("build
# constraints exclude all Go files") and the row FAILs for a lane that is fine -- and the usual
# workaround, an untagged doc.go, turns that into "[no test files]", a vacuous pass. `||` makes
# separate lanes ((a || b) && c is {a,c} and {b,c}); negated terms and static platform terms
# are dropped, as in extract_real_tags. One line per (lane, file): "<tag,tag,...><TAB><file>".
extract_real_lanes() {   # extract_real_lanes [dir]
  grep -rHE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} '^[[:space:]]*//go:build ' --include='*_test.go' "${1:-.}" 2>/dev/null \
    | awk -v static='^(candidate|ignore|linux|darwin|windows|freebsd|openbsd|netbsd|solaris|plan9|aix|dragonfly|illumos|ios|android|js|wasip1|wasm|amd64|arm64|arm|386|ppc64|ppc64le|mips[0-9a-z]*|riscv64|s390x|loong64|cgo|unix|gc|gccgo|purego|race|msan|asan|go1\.[0-9]+)$' '
      function isstatic(t) { return t ~ static || t == "ignore" }
      function cross(a, b,   na, nb, i, j, A, B, out) {
        na = split(a, A, "|"); nb = split(b, B, "|"); out = ""
        for (i = 1; i <= na; i++) for (j = 1; j <= nb; j++) out = out (out == "" ? "" : "|") A[i] " " B[j]
        return out }
      function peek() { return tok[pos] }
      function parse_or(   r, x) { r = parse_and(); while (peek() == "||") { pos++; x = parse_and(); r = r "|" x } return r }
      function parse_and(   r, x) { r = parse_atom(); while (peek() == "&&") { pos++; x = parse_atom(); r = cross(r, x) } return r }
      function parse_atom(   t, r, neg) {
        neg = 0
        while (peek() == "!") { neg = 1; pos++ }
        t = tok[pos]
        if (t == "(") { pos++; r = parse_or(); if (peek() == ")") pos++; return neg ? " " : r }
        pos++
        # A file whose constraint REQUIRES candidate is in the advisory candidate lane by definition
        # (candidate-lane-segregated): it must derive no blocking lane. Mark it; a negated candidate
        # (!candidate) is just a negation, ignored as in PS-7c.
        if (!neg && t == "candidate") return "@cand"
        if (neg || isstatic(t) || t !~ /^[A-Za-z0-9_.]+$/) return " "
        return t }
      {
        i = index($0, ":"); file = substr($0, 1, i - 1); expr = $0; sub(/^[^:]*:[[:space:]]*\/\/go:build[[:space:]]+/, "", expr)
        gsub(/\(/, " ( ", expr); gsub(/\)/, " ) ", expr); gsub(/&&/, " \\&\\& ", expr); gsub(/\|\|/, " || ", expr); gsub(/!/, " ! ", expr)
        n = split(expr, raw, /[[:space:]]+/); k = 0; delete tok
        for (i = 1; i <= n; i++) if (raw[i] != "") tok[++k] = raw[i]
        tok[k + 1] = ""; pos = 1
        alts = parse_or(); na = split(alts, A, "|")
        for (a = 1; a <= na; a++) {
          m = split(A[a], T, " "); delete seen; lane = ""; iscand = 0
          for (i = 1; i <= m; i++) if (T[i] == "@cand") iscand = 1
          if (iscand) continue
          for (i = 1; i <= m; i++) if (T[i] != "") seen[T[i]] = 1
          cnt = 0; delete L; for (x in seen) L[++cnt] = x
          for (i = 2; i <= cnt; i++) { v = L[i]; j = i - 1; while (j >= 1 && L[j] > v) { L[j + 1] = L[j]; j-- } L[j + 1] = v }
          for (i = 1; i <= cnt; i++) lane = lane (i > 1 ? "," : "") L[i]
          if (lane != "") print lane "\t" file
        }
      }' | sort -u
}
# A RUNBOOK token that shares a declared series prefix is a METRIC CITATION unless the
# runbook DEFINES it as its own check key. Measured on perps: /outboxz health-check keys
# (`event_broker`, `event_drain`, `snapshot_stream`) share the `event_`/`snapshot_`
# prefixes of declared series, were reported as non-existent series, and the repo
# deleted operator-facing keys from its runbook to pass; its real RUNBOOK then defined
# them in backticked prose ("`event_broker`: the broker connection's status") and
# mentioned them elsewhere (`event_broker` / `event_drain` fails).
# Rule: a runbook may define its own check keys; a key-defined NON-metric-shaped name is a
# term of the runbook, not a series. A token is DEFINED iff ANY occurrence is a KEY: wrapped
# in matching double quotes or matching backticks, then optional spaces, then `:`
# ("tok": or `tok`:). A defined non-metric token is never a citation, whatever its other
# occurrences. A token never defined as a key is evaluated PER OCCURRENCE (whole-token
# boundaries) and cited if ANY occurrence exists: prose, backticked mentions, JSON string
# VALUES ({"expr": "tok"}), dotted forms (tok.a.b), bash/yaml fences. No fence tracking.
# METRIC-SHAPED tokens (name ends in one of RUNBOOK_METRIC_SUFFIXES, the single list below)
# get NO key exemption: every occurrence, key or not, is a citation that must resolve to a
# declared series -- else a metric documented as a definition-list key (`x_state`: `ok`)
# goes silent when renamed, and {"event_ghost_total": 5} hides an undeclared metric.
# RESIDUAL HOLE: a suffix-less gauge documented only as a key (`queue_depth`: 3) is treated
# as a term and is not checked.
# Exact declared names are checked by the caller before this is consulted.
RUNBOOK_METRIC_SUFFIXES="_total _seconds _bytes _count _sum _bucket _ratio _state _info _ms _created _percent"
runbook_token_is_series_ref() {   # runbook_token_is_series_ref <token> <runbook>
  awk -v t="$1" -v sfx="$RUNBOOK_METRIC_SUFFIXES" '
    BEGIN {
      n = split(sfx, S, " ")
      for (k = 1; k <= n; k++) if (length(t) > length(S[k]) && substr(t, length(t) - length(S[k]) + 1) == S[k]) metric = 1
    }
    {
      line = $0; off = 0; L = length(t)
      while ((p = index(line, t)) > 0) {
        before = (off + p > 1) ? substr($0, off + p - 1, 1) : ""
        rest = substr(line, p + L)
        after = substr(rest, 1, 1)
        if (before !~ /[a-zA-Z0-9_]/ && after !~ /[a-zA-Z0-9_]/) {
          if (!metric && ((before == "\"" && after == "\"") || (before == "`" && after == "`")) && (rest ~ /^["`][[:space:]]*:/)) defined = 1
          else found = 1
        }
        off += p + L - 1; line = rest
      }
    }
    END { exit (found && !defined) ? 0 : 1 }' "$2"
}
# lane_tagonly_stats <lane> <go test -v output> <pkgs...>
# A lane is a build tag; its package ALSO holds untagged tests that run with or without it, so
# "go test -tags=<lane> exits 0" proves nothing about the lane (perps replaygen: 16 tag-only
# generators all SKIP without REPLAYGEN_OUT, the package's untagged tests passed, row said PASS).
# Tag-only tests = `go test -list .` WITH the tag minus WITHOUT it, per package. Prints one line:
#   <tag-only-total> <ran(pass+fail)> <skipped> <failed><TAB><first skip message>
#   (when tag-only-total is 0 and a tagged TestMain exists, the message is "testmain-suppressed")
# or, when either `go test -list` exits non-zero (a build break must not read as "0 tag-only"):
#   list-failed<TAB><tail of its output>
# Reads the -v output the lane run already produced, so nothing is run twice.
# A test counts as SKIPPED when it is SKIP, or it is PASS, has subtests, and every subtest is
# skipped -- recursively at any depth (a t.Run inside a t.Run inside a skipped leaf is still skipped).
lane_tagonly_stats() {
  local lane="$1" out="$2"; shift 2
  local tl="${TMPDIR:-/tmp}/lts.$$" lo lrc lp mode
  mkdir -p "$tl"
  # Listed in ONE `go test -list . <all pkgs>` call per tag state (a per-package loop cost 2-3x the
  # row's runtime on a 10-package lane); the output carries test names then `ok <pkg>` per package,
  # so the awk below attributes names to packages. Only when that combined call exits non-zero does
  # it fall back to PER PACKAGE listing: a package whose files are ALL tagged exits non-zero
  # ("build constraints exclude all Go files") WITHOUT the tag -- that is an empty untagged listing,
  # not a failure; any other non-zero exit (a build break) is a failed listing, never "0 tag-only tests".
  local parse='/^(Test|Example|Benchmark|Fuzz)[A-Za-z0-9_]*$/ {b[++n]=$0; next}
        /^ok[ \t]/ {split($0, a, /[ \t]+/); for (i=1;i<=n;i++) print a[2] "\t" b[i]; n=0}'
  for mode in with without; do
    : > "$tl/$mode"
    if [[ $mode == with ]]; then lo=$(go test -tags="$lane" -list . "$@" 2>&1); lrc=$?
    else lo=$(go test -list . "$@" 2>&1); lrc=$?; fi
    if (( lrc == 0 )); then
      printf '%s\n' "$lo" | awk -F'\t' "$parse" >> "$tl/$mode"
    else
      for lp in "$@"; do
        if [[ $mode == with ]]; then lo=$(go test -tags="$lane" -list . "$lp" 2>&1); lrc=$?
        else lo=$(go test -list . "$lp" 2>&1); lrc=$?; fi
        if (( lrc != 0 )) && ! grep -q 'build constraints exclude all Go files' <<<"$lo"; then
          printf 'list-failed\t%s\n' "$(printf '%s\n' "$lo" | grep . | tail -n 3 | tr '\n' ' ' | cut -c1-160)"; rm -rf "$tl"; return 0
        fi
        printf '%s\n' "$lo" | awk -F'\t' "$parse" >> "$tl/$mode"
      done
    fi
    sort -u "$tl/$mode" -o "$tl/$mode"
  done
  # Only Test* functions count: Benchmark*/Example*/Fuzz* are listed by -list but a plain
  # `go test -v` never runs them (an Example without an Output comment is only compiled), so
  # counting them would make "ran 0 skipped 0" look like a pass.
  comm -23 "$tl/with" "$tl/without" | awk -F'\t' '$2 ~ /^Test/' > "$tl/only"
  # A tagged TestMain that exits before m.Run suppresses `-list` (nothing is listed): with zero
  # tag-only tests, flag it so the verdict can name the cause instead of "only benchmarks/helpers".
  local tm=0 tf
  if [[ ! -s "$tl/only" ]]; then
    for lp in "$@"; do
      while IFS= read -r tf; do
        if grep -q '^//go:build' "$tf" && grep -q 'func TestMain(' "$tf"; then tm=1; break 2; fi
      done < <(find "${lp%/...}" -name '*_test.go' 2>/dev/null)
    done
  fi
  printf '%s\n' "$out" | awk -v onlyf="$tl/only" -v tm="$tm" '
    BEGIN { while ((getline l < onlyf) > 0) { only[l] = 1; total++ } }
    /^=== / { prev = ""; next }
    # a subtest result line (printed AFTER its parent'"'"'s --- line, indented one level per depth):
    # recorded as a node of the current package; the parent is resolved at package end
    /^[ \t]+--- (PASS|FAIL|SKIP): / { n++; st[n] = $2; nm[n] = $3; top[n] = 0; idx[$3] = n; next }
    # only the line that carries the t.Skip/t.Log message (file.go:NN: text) is a reason
    /^[ \t]+[^ \t]/ { l = $0; sub(/^[ \t]+/, "", l); if (l ~ /^[A-Za-z0-9_.\/-]+\.go:[0-9]+:/) prev = l; next }
    /^--- (PASS|FAIL|SKIP): / { n++; st[n] = $2; nm[n] = $3; msg[n] = prev; top[n] = 1; idx[$3] = n; prev = ""; next }
    /^(ok|FAIL)[ \t]+[^ \t]/ { pkg = $2
      # parent = the longest recorded prefix ending before a "/"; children are recorded after
      # their parent, so a reverse sweep sees every child before its parent
      for (i = 1; i <= n; i++) { par[i] = 0
        for (p = length(nm[i]); p > 0; p--)
          if (substr(nm[i], p, 1) == "/" && (substr(nm[i], 1, p - 1) in idx)) { par[i] = idx[substr(nm[i], 1, p - 1)]; break } }
      for (i = n; i >= 1; i--) {
        skp[i] = (st[i] == "SKIP:" || (st[i] == "PASS:" && nk[i] > 0 && nks[i] == nk[i])) ? 1 : 0
        if (par[i] > 0) { nk[par[i]]++; nks[par[i]] += skp[i] } }
      for (i = 1; i <= n; i++) if (top[i] && ((pkg "\t" nm[i]) in only)) {
        if (skp[i]) { sk++; if (first == "") first = (msg[i] != "" ? msg[i] : nm[i] " skipped") }
        else { ran++; if (st[i] == "FAIL:") fl++ } }
      n = 0; prev = ""; delete st; delete nm; delete msg; delete top; delete idx; delete par; delete skp; delete nk; delete nks }
    END { printf "%d %d %d %d\t%s\n", total, ran, sk, fl, (total == 0 && tm == 1 ? "testmain-suppressed" : substr(first, 1, 120)) }'
  rm -rf "$tl"
}
# lane_verdict <lane> <rc> <go test -v output> <lane_tagonly_stats line>
# The row's per-lane decision. Prints "<PASS|NA|FAIL><TAB><reason>". NA only when the lane's
# tag-only Test* functions exist and ALL skipped (the green came from untagged tests). FAIL when:
# rc != 0 (never softened to NA); no tests ran; `go test -list` failed; the lane holds ZERO
# tag-only Test* functions (benchmarks/helpers only prove nothing); or tests were listed but none ran.
lane_verdict() {
  local lane="$1" rc="$2" out="$3" st="$4" cnt tot ran skip msg
  if (( rc != 0 )); then
    local ev=""
    if declare -F go_fail_evidence >/dev/null; then ev=$(go_fail_evidence "$out" | grep .); fi
    [[ -n "$ev" ]] || ev=$(grep -m1 -E '^--- FAIL|^FAIL|panic:' <<<"$out" | cut -c1-120)
    printf 'FAIL\tlane '"'"'-tags=%s'"'"': %s\n' "$lane" "$ev"; return 0
  fi
  if grep -qE '\[no test files\]|build constraints exclude all Go files' <<<"$out"; then
    printf 'FAIL\tlane '"'"'-tags=%s'"'"' ran NO test (%s) -- a declared lane that executes nothing is not a pass\n' \
      "$lane" "$(grep -m1 -E '\[no test files\]|build constraints exclude' <<<"$out" | cut -c1-120)"; return 0
  fi
  if [[ "$st" == list-failed* ]]; then
    printf 'FAIL\tlane '"'"'-tags=%s'"'"': go test -list failed: %s\n' "$lane" "${st#*$'\t'}"; return 0
  fi
  cnt=${st%%$'\t'*}; msg=${st#*$'\t'}
  read -r tot ran skip _ <<<"$cnt"
  if (( ${tot:-0} == 0 )) && [[ "$msg" == testmain-suppressed ]]; then
    printf 'FAIL\tlane '"'"'-tags=%s'"'"': no tag-only tests listed under -tags=%s: listing suppressed by TestMain (it exits before tests are listed) -- make TestMain skip via t.Skip/flag instead of os.Exit\n' "$lane" "$lane"
  elif (( ${tot:-0} == 0 )); then
    printf 'FAIL\tlane '"'"'-tags=%s'"'"': no tag-only tests under -tags=%s: a lane holding only benchmarks/helpers proves nothing\n' "$lane" "$lane"
  elif (( ${ran:-0} == 0 && ${skip:-0} == 0 )); then
    printf 'FAIL\tlane '"'"'-tags=%s'"'"': listed %s tag-only tests but none ran\n' "$lane" "$tot"
  elif (( ran == 0 )); then
    printf 'NA\tlane '"'"'-tags=%s'"'"': all %s tag-only tests skipped: %s\n' "$lane" "$skip" "$msg"
  else
    printf 'PASS\t\n'
  fi
}
# lane_row_verdict <green-list> <red-list> <na-list> <distinct-pkg-count> <live_gate>
# The row's aggregation over the per-lane verdicts. Prints "<STATUS><TAB><detail>".
# Any red lane FAILs the row; all-NA is NA; otherwise PASS (carrying the NA note).
lane_row_verdict() {
  local green="$1" red="$2" na="$3" npkg="$4" live="$5" extra=""
  if [[ -n "$red" ]]; then
    printf 'FAIL\t%s%s\n' "$red" "${green:+ (green: $green)}"
  elif [[ -z "$green" && -n "$na" ]]; then
    printf 'NA\t%s -- the lane'"'"'s own tests did not execute (set its gating env to run them)\n' "$na"
  else
    [[ -n "$na" ]] && extra=" (NA: $na)"
    [[ -n "$live" ]] && extra+=" + env-gated live lane"
    printf 'PASS\tlane(s) %s run green in %s distinct pkg(s)%s\n' "$green" "$npkg" "$extra"
  fi
}
real_tags=$(extract_real_tags .)
live_gate=$(grep -rlE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'os\.Getenv\("[A-Z_]*LIVE[A-Z_]*"\)' --include='*_test.go' . 2>/dev/null | head -1)
if shard_run dynamic; then   # @shard-begin dynamic
if [[ -n "$real_tags" ]]; then
  # Scope each lane's run to the packages that actually CONTAIN its tagged files, and
  # keep the output.
  #
  # This used to be `go test -tags=$real_tag ./... >/dev/null 2>&1`, which is
  # wrong twice. It ran the WHOLE repo under the tag, so any unrelated flake
  # anywhere failed this row -- and then reported "the lane did not run green",
  # blaming a lane that was fine. And it discarded the output, so the FAIL
  # carried no evidence at all: the one thing a finding must always do is name
  # the defect.
  # EVERY tag is a lane and every lane must be green; the row names each one.
  rl_green=""; rl_red=""; rl_na=""; rl_allpkgs=""
  rl_lanes=$(extract_real_lanes . | cut -f1 | sort -u)
  [[ -n "$rl_lanes" ]] || rl_red="tags [$(echo $real_tags)] are declared but no lane could be derived from them -- a lane list that is empty runs nothing"
  # A lane file inside a nested Go module (its own go.mod, e.g. jobs/go/pgx) is not a package of the
  # root module: `go test ./jobs/go/pgx` from the root fails "[setup failed]". Each lane's package dirs
  # are grouped by the module that owns them and run from inside that module, so a nested live lane is
  # verified where it lives instead of skipped or blamed on setup. rl_triples: lane<TAB>module<TAB>pkg.
  rl_root=$PWD
  rl_triples=$(while IFS= read -r rl_l; do
      [[ -n "$rl_l" ]] || continue
      extract_real_lanes . | awk -F'\t' -v l="$rl_l" '$1 == l {print $2}' | xargs -n1 dirname 2>/dev/null | sort -u \
        | while IFS= read -r rl_d; do
            rl_d=${rl_d#./}; rl_m=$rl_d
            while [[ "$rl_m" != . && "$rl_m" != / && -n "$rl_m" && ! -f "$rl_m/go.mod" ]]; do rl_m=$(dirname "$rl_m"); done
            [[ -f "$rl_m/go.mod" ]] || rl_m=.
            if [[ "$rl_m" == . ]]; then rl_p=$rl_d; else rl_p=${rl_d#"$rl_m"}; rl_p=${rl_p#/}; fi
            [[ -n "$rl_p" ]] || rl_p=.
            printf '%s\t%s\t./%s\n' "$rl_l" "$rl_m" "${rl_p#./}"
          done
    done <<<"$rl_lanes")
  while IFS=$'\t' read -r rt rl_mod; do
    [[ -n "$rt" ]] || continue
    real_pkgs=$(awk -F'\t' -v l="$rt" -v m="$rl_mod" '$1 == l && $2 == m {print $3}' <<<"$rl_triples" | tr '\n' ' ')
    [[ -n "$real_pkgs" ]] || real_pkgs=./...
    rl_label="'-tags=$rt'"; [[ "$rl_mod" == . ]] || rl_label="'-tags=$rt' in module $rl_mod"
    cd "$rl_mod" || { rl_red+="${rl_red:+; }lane $rl_label: cannot enter module $rl_mod"; continue; }
    # shellcheck disable=SC2086
    rl_out=$(go test -v -tags="$rt" $real_pkgs -count=1 2>&1); rl_rc=$?
    # Per-lane decision lives in lane_verdict (selftested): rc!=0 FAIL, no tests FAIL, every
    # tag-only Test* skipped (or none) NA, else PASS.
    rl_st=""
    if (( rl_rc == 0 )) && ! grep -qE '\[no test files\]|build constraints exclude all Go files' <<<"$rl_out"; then
      # shellcheck disable=SC2086
      rl_st=$(lane_tagonly_stats "$rt" "$rl_out" $real_pkgs)
    fi
    cd "$rl_root" || exit 2
    rl_v=$(lane_verdict "$rt" "$rl_rc" "$rl_out" "$rl_st"); rl_vd=${rl_v%%$'\t'*}; rl_vr=${rl_v#*$'\t'}
    [[ "$rl_mod" == . ]] || rl_vr="[module $rl_mod] $rl_vr"
    case "$rl_vd" in
      PASS) rl_green+="${rl_green:+, }$rl_label"; rl_allpkgs+="$(printf '%s' "$real_pkgs" | tr ' ' '\n' | { if [[ "$rl_mod" == . ]]; then cat; else sed "s|^\./|$rl_mod/|"; fi; })"$'\n' ;;
      NA)   rl_na+="${rl_na:+; }$rl_vr" ;;
      *)    rl_red+="${rl_red:+; }$rl_vr" ;;
    esac
  done < <(cut -f1,2 <<<"$rl_triples" | sort -u)
  rl_npkg=$(count_distinct_lines "$rl_allpkgs")
  rl_rv=$(lane_row_verdict "$rl_green" "$rl_red" "$rl_na" "$rl_npkg" "$live_gate"); rl_rs=${rl_rv%%$'\t'*}; rl_rd=${rl_rv#*$'\t'}
  row "integration-real-lane" "$rl_rs" "$rl_rd"
elif [[ -n "$live_gate" ]]; then
  row "integration-real-lane" PASS "env-gated live lane only ($live_gate)"
else row "integration-real-lane" FAIL "every test is hermetic — no real-dependency lane"; fi
fi   # @shard-end

if shard_run dynamic; then   # @shard-begin dynamic
# --- 9. compatibility ------------------------------------------------------
# EXECUTED, not grepped, and matched on executable identifiers rather than
# prose.
#
# This row used to be `grep -rql "wire\|golden\|protoreflect\|unknown.field"`
# over every *_test.go. In marketdata 39 test files contain the word "wire" --
# in comments, in variable names, in the phrase "on the wire" -- so the row
# could not go red if every compatibility test in the repo were deleted and one
# comment survived. It certified a dimension the gap report presents as
# delivered, on the strength of a word.
#
# The markers below are all IDENTIFIERS that only appear in code that actually
# exercises the wire format: a protoreflect call, a golden-file comparison, an
# unknown-field round trip, a raw proto.Unmarshal. From the files carrying one,
# the test functions are extracted and RUN by name, and the row requires both a
# non-zero count and a green run -- the same shape replay-corpus and benchmarks
# already use in this file.
# A DIMENSION THAT CANNOT BE DECLINED IS A DIMENSION THAT MUST BE FAKED.
# Every other dimension row in this file honours a ratified decline; this one
# had no such branch, so a repo that publishes no wire format to anyone —
# which is exactly what this framework's own template is, its only egress
# being a LogSink that emits a log line — had no honest way to be green. Its
# choices were to invent a compatibility test or to carry a permanent red, and
# both teach that red is normal. Added 2026-08-29; the decline still costs a
# written reason in the spec, like every other one.
if declined "compatibility"; then
  row "compatibility" NA "ratified decline in $SPEC -- nothing here is parsed by a reader this repo does not own"
else
compat_files=$(grep -rl ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} -E 'protoreflect\.|\.golden|UnknownFields|proto\.Unmarshal' --include='*_test.go' . 2>/dev/null || true)
if [[ -z "$compat_files" ]]; then
  row "compatibility" FAIL "no compatibility tests: nothing in the tree calls protoreflect, compares a golden, round-trips unknown fields, or unmarshals raw proto"
else
  compat_funcs=$(grep -ho -E '^func (Test[A-Za-z0-9_]+)' $compat_files 2>/dev/null | awk '{print $2}' | sort -u)
  compat_n=$(printf '%s\n' "$compat_funcs" | sed '/^$/d' | wc -l | tr -d ' ')
  compat_pkgs=$(printf '%s\n' $compat_files | xargs -n1 dirname 2>/dev/null | sort -u | sed 's|^|./|;s|^\./\./|./|')
  if (( compat_n == 0 )); then
    row "compatibility" FAIL "files carry compatibility markers but declare no Test function -- nothing to run"
  else
    compat_re=$(printf '%s\n' "$compat_funcs" | sed '/^$/d' | paste -sd'|' -)
    if compat_out=$(go test -count=1 -run "^(${compat_re})\$" $compat_pkgs 2>&1); then
      row "compatibility" PASS "$compat_n wire/contract test(s) RAN green: $(printf '%s' "$compat_re" | cut -c1-90)"
    else
      row "compatibility" FAIL "compatibility tests red: $(go_fail_evidence "$compat_out" | grep . || grep -m1 -E '^--- FAIL|^FAIL|panic:' <<<"$compat_out" | cut -c1-120)"
    fi
  fi
fi
fi

fi   # @shard-end
if shard_run fuzzbench; then   # @shard-begin fuzzbench
# --- 10. performance: benchmarks exist, RUN, and have a baseline -----------
# "$nb benchmarks run" used to be a GREP of `func Benchmark` across every test
# file, while the run itself was untagged. Measured in clcsolutions/marketdata:
# 15 declared, all three benchmark files behind `//go:build candidate`, and
# ZERO compiled or executed -- the row printed "15 benchmarks run" for a
# command that ran none, and `go test`'s exit status was 0 because there was
# nothing to fail. The count now comes from the OUTPUT, the run carries the
# tags the benchmark files themselves declare, and the evidence names those
# tags so a performance dimension parked in an advisory lane is visible rather
# than implied.
bench_files=(); while IFS= read -r _l || [[ -n "$_l" ]]; do bench_files+=("$_l"); done < <(grep -rl ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'func Benchmark' --include='*_test.go' . 2>/dev/null | grep -v '^\./\.git/')
if ((${#bench_files[@]})); then
  bench_declared=$(grep -rh ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'func Benchmark' --include='*_test.go' . 2>/dev/null | wc -l | tr -d ' ')
  bench_tags=$(grep -h '^//go:build' ${bench_files[@]+"${bench_files[@]}"} 2>/dev/null \
    | sed 's|^//go:build||' | tr -c 'A-Za-z0-9_' ' ' | tr ' ' '\n' \
    | sed '/^$/d' | grep -vx 'ignore' | sort -u | tr '\n' ',' | sed 's/,$//')
  bench_out=$(go test -run='^$' -bench=. -benchtime=10x ${bench_tags:+-tags="$bench_tags"} ./... 2>&1)
  bench_ran=$(grep -cE '^Benchmark[A-Za-z0-9_]+' <<<"$bench_out")
  bench_ran=${bench_ran:-0}
  base=$(ls benchmarks/baseline-*.txt 2>/dev/null | head -1)
  if (( bench_ran == 0 )); then
    row "benchmarks" FAIL "$bench_declared declared, ZERO executed${bench_tags:+ under -tags='$bench_tags'} — a benchmark that never runs is a file, not a measurement"
  elif [[ -z "$base" ]]; then
    row "benchmarks" FAIL "$bench_ran benchmark(s) ran but no baseline recorded"
  else
    row "benchmarks" PASS "$bench_ran of $bench_declared declared benchmark(s) executed${bench_tags:+ under -tags='$bench_tags'}; baseline $base"
  fi
else row "benchmarks" FAIL "no benchmarks"; fi

# --- 11. profiling (on-demand capture, live endpoint, AND continuous) -------
#
# WHAT THIS ROW MEASURES, AND THE PART IT STILL DOES NOT.
#
# Two of the three signals below are ON-DEMAND: a capture script somebody runs,
# and an endpoint somebody scrapes while the incident is still live.
# dimensions.md §8 makes profiling the FOURTH observability signal and requires
# it CONTINUOUS in production -- always-on sampling shipped to a store with
# retention, so a profile of the process that was slow last Tuesday exists at
# all (Ren, Tune, Moseley, Shi, Rus, Hundt, "Google-Wide Profiling", IEEE Micro
# 30(4), 2010).
#
# This row used to say the continuous half "is not checkable from source" and
# measure only the two on-demand ones. That was true when it was written; it is
# now FALSE, and the cost of leaving it standing was measured, not imagined.
# clc-bitgo-marketdata shipped continuous profiling -- a Pyroscope client
# started from cmd/, mds_profiling_* series, an architecture test holding the
# wiring in place -- and this row still reported "no profiling at all", because
# that repo has neither benchmarks/profile.sh nor net/http/pprof. A repo with
# the STRONGER form failing a row about the absence of the WEAKER one is a row
# people learn to switch off. Five services shipping continuous profiling while
# the org gate reports zero is this file's own recurring failure, one level up:
# the row asserted more than it measured, in the direction that hides work.
#
# What IS checkable was DERIVED from the two repos that implement it
# (clc-binance-marketdata cmd/{aggregator,streamer}/main.go, clc-bitgo-marketdata
# cmd/{api,ingester}/main.go), not invented here:
#
#   1. the profiler is started AT THE COMPOSITION ROOT and its handle is KEPT --
#      `profiler := profiling.StartFromEnv(...)` in non-test cmd/ code, or the
#      underlying `pyroscope.Start(` for a repo that skips the house wrapper.
#      Matching the ASSIGNMENT rather than the identifier is the same discipline
#      the tracing row below had to learn three times: a grep for "pyroscope"
#      anywhere is satisfied by an import line and a comment.
#   2. whether it is actually running is OBSERVABLE in production -- a
#      `*_profiling_enabled` gauge, matched only inside a STRING LITERAL so the
#      paragraph of prose above a metric does not count as the metric.
#
# Both are required, because either alone is fooled: a start site with no gauge
# is a profiler nobody in production can confirm is up, and a gauge with no
# start site is a series that can only ever read 0.
#
# What is STILL not checkable from source, and is therefore still NOT claimed by
# a PASS: that a deployment actually sets the profiler's server address, that
# the uploads land, and that the store retains them. That lives in deployment
# config this repo cannot see -- which is precisely why signal (2) is required
# rather than nice to have: the gauge is what makes it answerable there.
# prof_capture used to be `[[ -f benchmarks/profile.sh ]]` -- a pure existence
# test, so a capture script that was syntactically broken, or that had been
# emptied to a stub, satisfied it and one PASS branch below rests on this signal
# plus prof_live alone. That is the shape the `benchmarks` row a few hundred
# lines up explicitly refuses in its own evidence string: "a benchmark that
# never runs is a file, not a measurement". The same sentence applies here and
# the row was not honouring it.
#
# Three conditions now, and the third is the one that mattered: the script must
# PARSE (`bash -n`), and must reference pprof in a command position rather than
# only in a comment. Measured 2026-08-29 in an instantiated template: the
# template's own profile.sh passes all three, and running it for real produced
# __internal_domain-cpu.prof and -mem.prof, so this is not a bar the shipped
# scaffold cannot clear.
#
# What is deliberately NOT done: executing it from here. It drives `go test
# -cpuprofile` over the package's benchmarks (~9s), which the `benchmarks` row
# already pays for separately, and a probe that silently doubles its own cost is
# a probe people stop running. The evidence string says so rather than implying
# the script was exercised.
prof_capture=no
if [[ -f benchmarks/profile.sh ]]; then
  # NO `bash -n` HERE, and its absence is the point.
  #
  # The first version of this check used `bash -n` to separate a broken script
  # from an inert one. gate-hygiene-fitness flagged it the same day under
  # BASH-N-AS-VALIDATION -- "parses and executes nothing; a script that dies on
  # its first line passes it" -- and the rule is right. Carving an exception for
  # my own code is precisely what that rule exists to prevent, so the check went
  # rather than the rule.
  #
  # Little is lost. `bash -n` only ever caught SYNTAX; a syntactically perfect
  # script that captures nothing was always the likelier failure, and the grep
  # below catches that as `inert`. What remains uncovered is a script whose
  # syntax is broken, which the rule's own text says bash -n does not really
  # cover either.
  if grep -qE '^[^#]*(go tool pprof|-cpuprofile|-memprofile|/debug/pprof)' benchmarks/profile.sh 2>/dev/null; then
    prof_capture=yes
  else
    prof_capture=inert
  fi
fi
# -rn + code_lines_only, not -rql. Third row in this file found taking a COMMENT
# for code on 2026-08-29 (after tracing-wired-in-prod and
# observability:log_handler_installed), and the same sentence applies: a line
# explaining that the pprof endpoint is env-gated names `net/http/pprof` without
# importing it, and satisfied this. `-l` gives filenames with nothing to filter,
# so the count has to come from `-n`.
prof_live=$([[ $(grep -rn ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} "net/http/pprof" --include='*.go' . 2>/dev/null \
  | code_lines_only | wc -l | tr -d ' ') -gt 0 ]] && echo yes || echo no)

# -i on the package qualifier only: `profiling.`, `Profiling.`, `pyroscope.`.
prof_cont_sites=$(grep -rnEi ':?=[[:space:]]*(profil|pyroscope)[A-Za-z0-9_]*\.[A-Za-z0-9_]*Start[A-Za-z0-9_]*\(' \
  --include='*.go' --exclude='*_test.go' cmd/ 2>/dev/null | code_lines_only | wc -l | tr -d ' ')
prof_cont_gauge=$(grep -rnE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} '"[A-Za-z0-9_]*_profiling_enabled' \
  --include='*.go' --exclude='*_test.go' . 2>/dev/null | code_lines_only \
  | grep -oE '"[A-Za-z0-9_]*_profiling_enabled' | tr -d '"' | sort -u | head -1)

# Cross-check against the emitted-metrics manifest when the repo has one. NOT a
# gate here -- observability-contract-checked below already owns "the manifest
# exists and a test reads it", and gating the same fact twice makes one repo's
# missing file red two rows and teaches nobody anything new. Reported, so a
# series that is emitted but undeclared is visible instead of silent.
prof_manifest=$(find . ${PROBE_FIND_PRUNE[@]+"${PROBE_FIND_PRUNE[@]}"} -name 'emitted-metrics.*' -print 2>/dev/null | head -1)
if [[ -z "$prof_cont_gauge" ]]; then prof_manifest_note=""
elif [[ -z "$prof_manifest" ]]; then
  prof_manifest_note="; no emitted-metrics.* manifest exists to cross-check it against — see observability-contract-checked"
# -wF, not a bare -q: this row's neighbour (runbook-citations-resolve) already
# had to be fixed once for exactly this, where a SUBSTRING search let
# `svc_units_conserved` resolve against the manifest line for
# `svc_units_conserved_violations_total`. `mds_profiling_enabled` must not be
# satisfied by a declared `mds_profiling_enabled_something`. Underscore is a
# word constituent, so -w is the right boundary here.
elif grep -qwF -- "$prof_cont_gauge" "$prof_manifest" 2>/dev/null; then
  prof_manifest_note="; declared in $prof_manifest"
else
  prof_manifest_note="; NOT declared in $prof_manifest — emitted but invisible to the manifest drift check"
fi

if (( prof_cont_sites > 0 )) && [[ -n "$prof_cont_gauge" ]]; then
  prof_continuous=yes
else
  prof_continuous=no
  if (( prof_cont_sites == 0 )) && [[ -z "$prof_cont_gauge" ]]; then
    prof_cont_why="no profiler started at a composition root in non-test cmd/, and no *_profiling_enabled series in source"
  elif (( prof_cont_sites == 0 )); then
    prof_cont_why="a $prof_cont_gauge series exists but nothing starts a profiler at a composition root in non-test cmd/ — a gauge that can only ever read 0"
  else
    prof_cont_why="$prof_cont_sites composition-root start site(s) in cmd/ but no *_profiling_enabled series in source — nothing in production can tell whether the profiler is actually up"
  fi
fi

prof_ondemand="capture=$prof_capture live=$prof_live"
prof_unproven="NOT proven here: that a deployment sets the profiler's server address, that uploads land, or that the store retains them — deployment config this repo cannot see; $prof_cont_gauge is what answers it in production. Nor was benchmarks/profile.sh EXECUTED: it is checked for existence, a real pprof invocation outside a comment, which is strictly more than the file-existence test this used to be, and strictly less than running it. Syntax is deliberately NOT parse-checked: that would be gate-hygiene BASH-N-AS-VALIDATION, and the rule applies to this file too"
if [[ "$prof_continuous" == yes && "$prof_capture" == yes && "$prof_live" == yes ]]; then
  row "profiling" PASS "CONTINUOUS ($prof_cont_sites composition-root start site(s) in non-test cmd/ keeping the profiler handle, observable as $prof_cont_gauge$prof_manifest_note) AND both on-demand halves ($prof_ondemand). $prof_unproven"
elif [[ "$prof_continuous" == yes ]]; then
  row "profiling" PASS "CONTINUOUS ($prof_cont_sites composition-root start site(s) in non-test cmd/ keeping the profiler handle, observable as $prof_cont_gauge$prof_manifest_note) — the form dimensions.md §8 actually requires. The weaker ON-DEMAND path is incomplete ($prof_ondemand): no ad-hoc capture for an incident that needs a profile of THIS process now. $prof_unproven"
elif [[ "$prof_capture" == yes && "$prof_live" == yes ]]; then
  row "profiling" PASS "capture script + env-gated live endpoint — the ON-DEMAND half only. The CONTINUOUS half dimensions.md §8 requires was CHECKED FOR AND NOT FOUND: $prof_cont_why"
elif [[ "$prof_capture" == yes || "$prof_live" == yes ]]; then
  row "profiling" FAIL "only half of the on-demand path present ($prof_ondemand), and no continuous profiling either: $prof_cont_why"
else
  row "profiling" FAIL "no profiling at all: $prof_ondemand, and $prof_cont_why (claiming 'documented' is the known lie)"
fi

fi   # @shard-end
# --- 12. recovery / replay corpus -----------------------------------------
if shard_run dynamic; then   # @shard-begin dynamic
# A corpus is recognised by a DECLARED SHAPE, not one file name: any fixture dir
# holding events.json (event-log fixtures), or fixture.yaml together with
# ops.json (CRUD fixtures: a recorded sequence of writes driven through the real
# write path). A bare dir, or fixture.yaml alone, is NOT a corpus.
rc_events=no; rc_ops=no; rc_d=""
for rc_d in regressions/*/; do
  [[ -f "${rc_d}events.json" ]] && rc_events=yes
  [[ -f "${rc_d}fixture.yaml" && -f "${rc_d}ops.json" ]] && rc_ops=yes
done
# An ops corpus owes the SAME non-vacuity an events one gets from its harness: a
# Replay|Regression test that actually reads ops.json. Without it `go test -run`
# matches nothing and passes over fixtures nobody drives.
rc_ops_driven=yes
if [[ "$rc_events" == no && "$rc_ops" == yes ]]; then
  rc_ops_driven=no
  rc_ops_files=$(find . -name '*_test.go' -not -path './.git/*' -not -path './vendor/*' -not -path './node_modules/*' -exec grep -l 'ops\.json' {} + 2>/dev/null || true)
  if [[ -n "$rc_ops_files" ]]; then
    # shellcheck disable=SC2086
    if grep -Eq '^func Test[A-Za-z0-9_]*(Replay|Regression)' $rc_ops_files 2>/dev/null; then rc_ops_driven=yes; fi
  fi
fi
if [[ "$rc_events" == yes || "$rc_ops" == yes ]]; then
  n=$(ls -d regressions/*/ 2>/dev/null | wc -l | tr -d ' ')
  if [[ "$rc_ops_driven" == no ]]; then
    row "replay-corpus" FAIL "$n fixtures (ops.json) but no Test*Replay*/Test*Regression* in a *_test.go reads ops.json -- the corpus is not driven by anything"
  elif rc_out=$(go test ./... -run 'Replay|Regression' -count=1 2>&1); then
    row "replay-corpus" PASS "$n fixtures, harness green"
  else rc_ev=$(go_fail_evidence "$rc_out"); row "replay-corpus" FAIL "$n fixtures but the harness did not run${rc_ev:+: $rc_ev}"; fi
else
  # NOT excusable by declining event_sourcing, which this row used to allow.
  # The two are different things: the event LOG is derived from whether the
  # workload is a fold over an ordered stream, while the CORPUS is fixtures
  # driven through the real decode->core->serve path asserting invariants at
  # every transition. That is worth having whether or not the fixtures came
  # from a durable log -- so a repo that declines event sourcing still owes
  # its regression corpus, and letting one excuse the other turned a
  # derivation into an escape hatch.
  row "replay-corpus" FAIL "no replay corpus -- required regardless of whether event sourcing applies (the LOG is derived, the CORPUS is not)"
fi
fi   # @shard-end

# implemented_test reads an OPTIONAL `implemented:` block from the spec:
#
#   implemented:
#     effect_journal_outbox: ./internal/adapter/out/store TestOutbox_SurvivesARestart
#
# i.e. a package and the test that PROVES the dimension. The probe then RUNS
# that test and requires it green. Same design as a ratification package's
# non_vacuity_check: the artifact names an executable check and the probe
# executes it, rather than the probe guessing from a keyword.
# ONE LITERAL, INTERPOLATED — not transcribed into each awk program.
#
# FIVE functions walk the spec with an `inblock` state machine, and a block
# scalar is CONTENT to all five: `notes: >` followed by prose that spells
# `durable_outbox: TBD` must not be read as a declaration. Only `spec_field`
# ever learned that.
#
# The count was "four" until the reconciliation merge of 2026-08-26 and is
# re-measured here rather than carried: `spec_seq_count` joined the walkers on
# fix/registry-gate-block-scalars-and-template-rot, which is a different branch
# from the one that wrote this sentence, so no single diff ever showed both. The
# authority is the interpolation count -- `grep -c 'SPEC_AWK_LIB"'` in this file
# -- which is 5: implemented_test, spec_seq_count, spec_field, driven_symbol,
# driven_keys.
#
# The three readings below are the ORIGINAL measurement, taken on spec_field's
# three siblings at the time -- they are kept exactly as measured and are not
# re-run here. They document why the walker had to be shared; they were never a
# census of the walkers:
#
#   driven_symbol durable_outbox  ->  ESTO-ES-PROSA   (the real value is
#                                     store.OpenDurable, two lines below)
#   driven_keys                   ->  notes durable_outbox durable_outbox
#                                     (a phantom key from the body, and the
#                                     real one listed twice)
#
# The previous attempt "shared" the opener by writing it out a second time in
# awk ERE. That is not sharing: the two had already diverged, and the fix
# reached one of four call sites. This file records the same mistake FIVE times
# for marker rows -- one row repaired while a sibling a few lines away kept the
# bug -- so the sixth repetition is not another per-function patch.
#
# `is_block_header` carries the node-property and colon-optional grammar the
# bash opener in check-registries.sh uses; `block_body` answers "is this line
# inside the block that is open", which is what every caller actually needs.


implemented_test() {
  awk -v key="$1" "$SPEC_AWK_LIB"'
    /^implemented:/ { inblock=1; next }
    inblock && /^[a-z_]+:/ { inblock=0 }
    inblock {
      ind = indent_of()
      if (inblk) { if ($0 ~ /^[[:space:]]*$/) next; if (ind > blkind) next; inblk = 0 }
      line = txt()
      if (is_block_header(line)) { blkind = ind; inblk = 1; next }
      if (line ~ "^" key ":") { sub("^" key ":[[:space:]]*", "", line); print line; exit }
    }
  ' "$SPEC" 2>/dev/null
}

# Three dimensions whose only non-FAIL path used to be a ratified DECLINE.
#
# effect_journal_outbox and backup_restore_test had NO implementation branch
# at all: a repo that genuinely built a durable outbox could either declare it
# declined -- a lie that turns the row NA -- or take a FAIL. The probe could
# not record the good outcome, which pressured every repo toward writing a
# false decline to get green. A gate whose output stops corresponding to
# reality is the defect this file exists to prevent.
#
# reconciliation had a branch, but it was `grep -rqi "reconcil"` -- a keyword
# search over the code under review, satisfied by a comment saying
# reconciliation is NOT implemented. It is kept as a fallback so existing
# repos do not go red, but the evidence string now says it was a keyword
# match, so the weakness is visible in the report instead of reading as proof.
# effect_journal_atomic joins this loop deliberately: it uses the same
# implemented:/declined machinery, so the only way to claim it is to name a
# test the probe then EXECUTES. A row that grepped for "outbox" or "atomic"
# would be this file's oldest mistake for the fourth time -- and it would be
# especially useless here, since the defect this checks for is present in code
# that says "outbox" everywhere. The proving test has a specific shape: crash
# between the state commit and the effect journal, recover, and assert the
# effect is still delivered.
#
# implemented_row runs the shared "the spec names a test and the probe EXECUTES
# it" check for one key, and emits a row under the given label. Every dimension
# added after scalability uses this rather than copying the loop, because the
# copy is where the keyword-grep habit creeps back in: this helper cannot be
# satisfied by a word appearing anywhere.
implemented_row() { # implemented_row <label> <spec-key> <extra-fail-hint>
  # It EXECUTES a named test, so every id it emits is owned by group `dynamic`
  # (see SHARDING); in any other shard it does nothing at all.
  # (shard_order_key still counts the row it would have emitted, so ungated
  # code keeps the same row sequence in every shard.)
  if ! shard_run dynamic; then shard_order_key "$1"; return 0; fi
  local label="$1" key="$2" hint="${3:-}"
  if declined "$key"; then row "$label" NA "ratified decline in $SPEC"; return; fi
  local spec_test; spec_test="$(implemented_test "$key")"
  if [[ -z "$spec_test" ]]; then
    row "$label" FAIL "not declined, and no implemented.$key in $SPEC naming the test that proves it${hint:+ -- $hint}"
    return
  fi
  local it_pkg="${spec_test%% *}" it_name="${spec_test##* }"
  if [[ -z "$it_pkg" || "$it_pkg" == "$it_name" ]]; then
    row "$label" FAIL "spec's implemented.$key must be '<package> <TestName>', got '$spec_test'"
    return
  fi
  # `go test -list` prints NOTHING when the package fails to build, which is
  # indistinguishable from "the test is gone" unless you look at why. The first
  # version of this helper did not, and reported a compile error somewhere else
  # in the repo as "the evidence has decayed" -- blaming the spec, which is
  # correct-sounding, actionable, and wrong. Same class as the coverage row that
  # rendered an evidence-free FAIL: a gate that misattributes a failure sends
  # someone to edit the one file that was fine.
  local list_out list_rc
  list_out="$(go test "$it_pkg" -list "^${it_name}$" 2>&1)"; list_rc=$?
  if (( list_rc != 0 )); then
    row "$label" FAIL "cannot evaluate $it_name: $it_pkg does not build -- this is a BUILD failure, not a decayed spec: $(grep -m1 -oE '[^ ]+\.go:[0-9]+:[0-9]+: .*' <<<"$list_out" | cut -c1-90)"
  elif ! grep -qx "$it_name" <<<"$list_out"; then
    row "$label" FAIL "spec names $it_name in $it_pkg but no such test exists -- the evidence has decayed"
  elif go test "$it_pkg" -run "^${it_name}$" -count=1 >/dev/null 2>&1; then
    row "$label" PASS "proven by $it_name ($it_pkg), executed this run"
  else
    row "$label" FAIL "$it_name ($it_pkg) is RED -- the dimension it proves is not implemented"
  fi
}

for k in effect_journal_outbox effect_journal_atomic reconciliation backup_restore_test; do
  if [[ -n "$(implemented_test "$k")" ]] || declined "$k"; then
    implemented_row "$k" "$k"
    continue
  fi

  case "$k" in
    reconciliation)
      grep -rqi ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} "reconcil" --include='*.go' . \
        && row "$k" PASS "keyword match only (no implemented.$k in $SPEC naming a test to execute)" \
        || row "$k" FAIL "no reconciliation and no ratified decline";;
    *) row "$k" FAIL "not implemented, not declined, and no implemented.$k in $SPEC naming the test that proves it";;
  esac
done

# --- 12b. scalability (dimension 12) --------------------------------------
#
# REQUIRED BY DEFAULT, every tier: a system must scale vertically AND
# horizontally unless the spec ratifies a decline saying why not.
#
# The three testable sub-dimensions reuse implemented_test above, so the probe
# EXECUTES the named test rather than guessing. A row here that grepped for
# "snapshot" or "compact" would repeat this file's own worst habit -- the
# `grep -qi "reconcil"` satisfied by a comment saying reconciliation is absent,
# and the `mutation` keyword search satisfied by typing the word. Both shipped.
for k in bounded_boot bounded_storage egress_backpressure; do
  implemented_row "scalability:$k" "$k"
done

# spec_field reads one scalar from a named top-level block of the spec:
#
#   spec_field scalability partition_key   ->  the value, or empty
#
# Declarations, not tests: no test can tell you what a workload's partition key
# SHOULD be, or how long history ought to be kept, and pretending otherwise
# would be a worse gate than an honest declaration check. What a declaration
# check CAN do is refuse the placeholder someone types to get green, which is
# what every caller below does.
# RECONCILIACION (merge de fix/registry-gate-block-scalars-and-template-rot):
# aca chocaron DOS FUNCIONES DISTINTAS, no dos versiones de una. grep_x viene de
# la linea de comment-stripping y lo usan ci-runs-integration-lane,
# changed-line-coverage, artifact-provenance y secret-scan-all-triggers;
# spec_seq_count viene de esta rama y le da conciencia de block scalars al conteo
# de entradas del spec. Se quedan las dos. Git las marco en conflicto solo porque
# ambas ramas insertaron en el mismo punto, delante de spec_field().
grep_x() {   # grep_x [grep-flags...] <extended-regex> <path>... -> matching FILES
  local flags=()
  # `--` ENDS THE FLAGS. Without this, a pattern that legitimately starts with a
  # dash is eaten by the loop and never reaches grep: `grep_x -- '-fuzz=' $wf`
  # consumed BOTH `--` and `-fuzz=` as flags, so the pattern position fell to a
  # path and the call returned empty -- a row silently reporting "not found" for
  # something present. Reproduced on this tree: `grep_x -- '-fuzz='` returned
  # nothing where `grep_x 'fuzz='` returned the file. Reported by fd1az.
  while [[ "${1:-}" == -* ]]; do
    if [[ "$1" == "--" ]]; then shift; break; fi
    flags+=("$1"); shift
  done
  local pat="$1"; shift
  # `stripped` is LOCAL. It is a new variable in this helper and there is
  # another `stripped` at top level further down; a leaked global would have
  # them share storage in a 2000-line script under `set -u`. Benign today
  # because that one is assigned immediately before use, which is exactly the
  # kind of "benign today" that stops being true in a later edit.
  local f stripped
  while IFS= read -r f; do
    [[ -f "$f" ]] || continue
    # Not a pipe into `grep -q`: see the SIGPIPE/pipefail note at the series
    # contract below. This helper is the most-called line in the probe, so an
    # intermittent 141 here would move ANY row, not one.
    stripped=$(sed 's/#.*$//' "$f" 2>/dev/null || true)
    if grep -qE "${flags[@]+"${flags[@]}"}" -- "$pat" <<<"$stripped"; then
      printf '%s\n' "$f"
    fi
  done < <(grep -rlE "${flags[@]+"${flags[@]}"}" -- "$pat" "$@" 2>/dev/null || true)
}

# spec_seq_count counts the ENTRIES of a top-level sequence in the spec:
#
#   spec_seq_count invariants   ->  how many `- ` items `invariants:` declares
#
# LIFTED INTO A FUNCTION so the selftest can assert it directly, the same
# reason extract_real_tag and spec_field were. It was two inline awks that
# counted dashed lines with no block awareness at all -- sharing the walker had
# reached four of the six awks that read this file, and these were the other
# two. (That "six" counts awk PROGRAMS at the time of this change, before the
# two below were folded into this one function. Today the walker is shared by
# FIVE functions -- the authority is `grep -c 'SPEC_AWK_LIB"'` in this file, not
# this sentence, which is kept as the record of why the lift happened.)
# A block scalar inside an entry then inflated the count with its own
# prose: measured on valid YAML with ONE invariant whose `notes: |` body lists
# two bullet points, `ratified_n` reported 3. The row's evidence then claims
# more ratified invariants than the spec declares -- an over-count in the
# direction that flatters. Reported by agatticelli.

spec_field() {
  awk -v block="$1" -v key="$2" "$SPEC_AWK_LIB"'

    $0 ~ "^" block ":" { inblock=1; next }
    inblock && /^[a-z_]+:/ { inblock=0 }
    inblock {
      ind = indent_of()
      # INSIDE A BLOCK BODY: consume it whatever key opened it.
      if (inblk) {
        if ($0 ~ /^[[:space:]]*$/) next
        if (ind > blkind) { if (want) body = (body == "" ? txt() : body " " txt()); next }
        inblk = 0
        if (want) { print body; exit }
        # not the requested key: this line ended the block and is still
        # structure, so fall through and examine it below.
      }
      line = txt()
      if (is_block_header(line)) {
        blkind = ind; inblk = 1; body = ""; want = (line ~ "^" key ":")
        next
      }
      if (line ~ "^" key ":") {
        sub("^" key ":[[:space:]]*", "", line)
        # STRIP THE TRAILING COMMENT FROM THE VALUE TOO. Only here, on the
        # scalar path: inside a block BODY a `#` is content and must survive.
        # Without this the row got `el-valor-real   # ver nota: |` and compared
        # a declaration against a string carrying its own annotation.
        line = strip_comment(line)
        sub(/[[:space:]]+$/, "", line)
        gsub(/^"|"$/, "", line)
        print line; exit
      }
    }
    END { if (inblk && want) print body }
  ' "$SPEC" 2>/dev/null
}

# scalability_field is spec_field pinned to the scalability block, kept so the
# rows below read the way they did when they were written.
scalability_field() { spec_field scalability "$1"; }

# placeholder_value reports whether a declaration is one of the words people
# type to make a required field go green without answering it. Shared by every
# declaration row, because otherwise each grows its own drifting list.
placeholder_value() {
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -d ' ')" in
    ""|todo|tbd|none|n/a|na|null|"-"|unknown|fixme|xxx) return 0 ;;
    *) return 1 ;;
  esac
}

# driven_symbol reads one entry from the spec's `driven:` block:
#
#   driven_symbol durable_outbox   ->  store.OpenDurable
#
# See the driven-mechanisms row for why this block exists and why it is
# checked against a LINKED BINARY rather than against source.
driven_symbol() {
  awk -v key="$1" "$SPEC_AWK_LIB"'
    /^driven:/ { inblock=1; next }
    inblock && /^[a-z_]+:/ { inblock=0 }
    inblock {
      ind = indent_of()
      if (inblk) { if ($0 ~ /^[[:space:]]*$/) next; if (ind > blkind) next; inblk = 0 }
      line = txt()
      if (is_block_header(line)) { blkind = ind; inblk = 1; next }
      if (line ~ "^" key ":") { sub("^" key ":[[:space:]]*", "", line); gsub(/^"|"$/, "", line); print line; exit }
    }
  ' "$SPEC" 2>/dev/null
}

# driven_keys lists every key declared under `driven:`.
driven_keys() {
  awk "$SPEC_AWK_LIB"'
    /^driven:/ { inblock=1; next }
    inblock && /^[a-z_]+:/ { inblock=0 }
    inblock {
      ind = indent_of()
      if (inblk) { if ($0 ~ /^[[:space:]]*$/) next; if (ind > blkind) next; inblk = 0 }
      line = txt()
      if (is_block_header(line)) { blkind = ind; inblk = 1 }
      if ($0 ~ /^[[:space:]]+[a-z_]+:/) { sub(/:.*$/, "", line); print line }
    }
  ' "$SPEC" 2>/dev/null
}


# A presence check is weak, so both fields below are constrained rather than
# free text. partition_key rejects the placeholders someone types to get green,
# and the honest "there is no key" answer is routed to the DECLINE path, which
# costs a written reason in out_of_scope. durability_trade takes a closed
# vocabulary: a fixed set is far harder to satisfy accidentally than prose.
if declined "partition_key"; then
  row "scalability:partition_key" NA "single-writer ratified as a decline in $SPEC"
else
  pk="$(scalability_field partition_key)"
  pk_norm="$(printf '%s' "$pk" | tr '[:upper:]' '[:lower:]' | tr -d ' ')"
  case "$pk_norm" in
    ""|todo|tbd|none|n/a|na|null|"-"|unknown|fixme)
      row "scalability:partition_key" FAIL "scalability.partition_key in $SPEC is '${pk:-<absent>}' -- name the key, or ratify a decline explaining why the workload is genuinely single-writer";;
    *) row "scalability:partition_key" PASS "partitions on '$pk'";;
  esac
fi

dt="$(scalability_field durability_trade)"
dt_norm="$(printf '%s' "$dt" | tr '[:upper:]' '[:lower:]' | tr -d ' ')"
case "$dt_norm" in
  fsync_per_event|group_commit|no_durable_writes)
    row "scalability:durability_trade" PASS "declared: $dt_norm";;
  *)
    row "scalability:durability_trade" FAIL "scalability.durability_trade in $SPEC is '${dt:-<absent>}' -- must be one of fsync_per_event | group_commit | no_durable_writes, so the hot path's loss window is a stated choice rather than an accident";;
esac

# --- 12c. bounded auto-recovery (dimension 13) ----------------------------
#
# Dimension 8 asks whether a failure is VISIBLE. This asks whether the system
# comes BACK. Both defects that motivated it were counted, logged and panelled,
# and neither ever recovered without a human: an undecodable message wedged a
# consumer forever because the cursor could not advance past it, and an
# upstream that restarted its own history left the consumer polling a position
# that no longer existed, receiving nothing, silently, indefinitely.
#
# The proving test has a specific shape and it is worth stating, because a test
# that merely asserts "the error is counted" would satisfy a lazier reading:
# INDUCE the failure, then assert the system returns to normal operation with
# no intervention. A failure you can provoke is a recovery you can time.
implemented_row "auto-recovery:self_recovery" self_recovery \
  "the test must INDUCE a detected failure and prove the system returns unaided, not merely that the failure is counted"

# recovery_bound is a declaration: no test can tell you what recovery latency
# this workload is willing to tolerate. "manual" is an HONEST answer for a mode
# that genuinely needs a human, and it routes to the decline path so that
# answer costs a written reason instead of a shrug.
if declined "recovery_bound"; then
  row "auto-recovery:recovery_bound" NA "manual intervention ratified as a decline in $SPEC"
else
  rb="$(spec_field auto_recovery recovery_bound)"
  rb_norm="$(printf '%s' "$rb" | tr '[:upper:]' '[:lower:]' | tr -d ' ')"
  if placeholder_value "$rb"; then
    row "auto-recovery:recovery_bound" FAIL "auto_recovery.recovery_bound in $SPEC is '${rb:-<absent>}' -- state the maximum time to self-recovery"
  elif [[ "$rb_norm" == "manual" || "$rb_norm" == "unbounded" || "$rb_norm" == "never" ]]; then
    row "auto-recovery:recovery_bound" FAIL "auto_recovery.recovery_bound is '$rb' -- a mode that never returns unaided is a ratified DECLINE with its reason, not a bound"
  elif [[ "$rb_norm" =~ ^[0-9]+(ms|s|m|h)$ ]]; then
    row "auto-recovery:recovery_bound" PASS "returns unaided within $rb"
  else
    row "auto-recovery:recovery_bound" FAIL "auto_recovery.recovery_bound is '$rb' -- must be a duration like 30s / 5m / 2h, so the bound is checkable rather than adjectival"
  fi
fi

# --- 12d. the published contract (dimension 14) ---------------------------
#
# The asymmetry this exists for, observed in a service built from this
# template: it versioned the formats only IT read with real rigour --
# schema_version per record, write-one-read-many, golden fixtures per version,
# loud refusal on unknown -- while the payload it PUBLISHED to other people's
# consumers carried fourteen JSON fields and no version at all.
#
# That is backwards from where the cost falls. You can migrate your own log
# whenever you like, because you are the only reader. You cannot migrate
# someone else's consumer. A published event is an API.
#
# --- backup / restore ---------------------------------------------------
#
# tier-policy: `backup_restore_test: required_if_durable_state`. Third key off
# policy-coverage's known-unscored work list; its demo is backup-restore-demo,
# and the demo's whole finding is the hint below -- a restore checked by ROW
# COUNT passes over a corrupted ledger, because the count is right and the
# money is wrong.
#
# Uses implemented_row rather than a bespoke check, deliberately: that path
# already resolves a ratified decline to NA, requires the spec to NAME the test,
# and EXECUTES it rather than grepping for its existence. A hand-rolled row here
# would be a fourth copy of logic already proven, which is the two-lists defect
# this file keeps relearning.
implemented_row "backup-restore-test" backup_restore_test \
  "the test must RESTORE from a backup and then verify an INVARIANT of the restored state -- a row-count check passes over a corrupted ledger, which is exactly what backup-restore-demo demonstrates"

# Kept separate from the `compatibility` row above on purpose: that row is
# satisfied by any wire or golden test, including one over a format nobody
# outside this repo parses. The audience is what makes this expensive, so the
# audience is what it keys on.
if declined "published_contract"; then
  row "published-contract:versioned"    NA "nothing published to a foreign consumer; declined in $SPEC"
  row "published-contract:shape_pinned" NA "nothing published to a foreign consumer; declined in $SPEC"
  row "published-contract:policy"       NA "nothing published to a foreign consumer; declined in $SPEC"
else
  implemented_row "published-contract:versioned" published_contract_versioned \
    "the test must assert the emitted payload carries a version a consumer can branch on"
  implemented_row "published-contract:shape_pinned" published_contract_shape \
    "the test must FAIL when the emitted shape changes -- a golden over what you publish, not over what you store"

  cp_="$(spec_field published_contract compatibility_policy)"
  cp_norm="$(printf '%s' "$cp_" | tr '[:upper:]' '[:lower:]' | tr -d ' ')"
  case "$cp_norm" in
    expand_contract|versioned_envelope)
      row "published-contract:policy" PASS "declared: $cp_norm";;
    *)
      row "published-contract:policy" FAIL "published_contract.compatibility_policy in $SPEC is '${cp_:-<absent>}' -- must be expand_contract | versioned_envelope, or decline published_contract if nothing leaves this repo";;
  esac
fi

# --- 12e. data lifecycle (dimension 15) -----------------------------------
#
# This framework pushes services toward event sourcing, so it creates this
# problem and owes an answer to it. "Delete this subject's data" is genuinely
# hard against an immutable append-only log, and harder once a snapshot has
# folded that data in -- deleting the log entry leaves the snapshot holding it.
#
# retention_policy is NOT bounded_storage. That row asks whether SOMETHING
# prunes the store; this one asks how long history is deliberately kept, which
# is a different question with a different owner: one is an engineering bound,
# the other is a policy commitment.
if declined "retention_policy"; then
  row "data-lifecycle:retention" NA "ratified decline in $SPEC"
else
  rp="$(spec_field data_lifecycle retention_policy)"
  if placeholder_value "$rp"; then
    row "data-lifecycle:retention" FAIL "data_lifecycle.retention_policy in $SPEC is '${rp:-<absent>}' -- state how long history is kept and what bounds it"
  else
    row "data-lifecycle:retention" PASS "retention: $rp"
  fi
fi

dm="$(spec_field data_lifecycle deletion_mechanism)"
dm_norm="$(printf '%s' "$dm" | tr '[:upper:]' '[:lower:]' | tr -d ' ')"
case "$dm_norm" in
  crypto_shredding|tombstone_rebuild|log_expiry)
    # A real mechanism is claimed, so it owes a test that proves a deletion
    # request actually removes the data -- snapshots included.
    row "data-lifecycle:deletion_mechanism" PASS "declared: $dm_norm"
    implemented_row "data-lifecycle:subject_deletion" subject_deletion \
      "the test must prove a deletion request removes the data from the log AND from any snapshot that already folded it in";;
  no_subject_data)
    row "data-lifecycle:deletion_mechanism" PASS "declared: no_subject_data (no deletable subject exists)"
    row "data-lifecycle:subject_deletion" NA "no subject data to delete";;
  *)
    row "data-lifecycle:deletion_mechanism" FAIL "data_lifecycle.deletion_mechanism in $SPEC is '${dm:-<absent>}' -- must be crypto_shredding | tombstone_rebuild | log_expiry | no_subject_data; an immutable log makes this a design-time choice, not a later one"
    row "data-lifecycle:subject_deletion" FAIL "no deletion mechanism declared, so nothing can prove deletion works";;
esac

# --- 13. observability: contract CHECKED, tracer WIRED --------------------
# The row's CLAIM is "a test compares emitted signals to the manifest", so the
# check has to be about a test READING the manifest and PASSING -- not about a
# string. It used to fire on the literal "emitted-metrics" or "spans.yaml"
# appearing anywhere in any *_test.go, which a comment satisfies; a repo could
# delete the comparison, keep the sentence describing it, and stay green while
# the manifest went back to being documentation. Now: the manifest must exist,
# EVERY manifest must have a test that both names it AND actually reads a file, and those test packages
# must run green (one read manifest never vouches for an unread one).
if shard_run dynamic; then   # @shard-begin dynamic
obs_manifests=(); while IFS= read -r _l || [[ -n "$_l" ]]; do obs_manifests+=("$_l"); done < <(find . ${PROBE_FIND_PRUNE[@]+"${PROBE_FIND_PRUNE[@]}"} \
  \( -name 'spans.yaml' -o -name 'emitted-metrics.*' \) -print 2>/dev/null)
if ((${#obs_manifests[@]} == 0)); then
  row "observability-contract-checked" FAIL "no spans.yaml / emitted-metrics.* manifest exists at all"
else
  obs_readers=""
  obs_unread=""
  obs_reasons=""
  # Strip Go comments (`//` to end of line, `/* */` blocks across lines) while
  # leaving string contents intact: string- and backtick-aware, skips rune
  # literals. Best-effort for exotic lexing, exact for ordinary test files.
  obs_strip() {
    awk 'BEGIN { blk = 0; bt = 0 }
    { line = $0; out = ""; n = length(line); i = 1; dq = 0
      while (i <= n) {
        c = substr(line, i, 1); c2 = substr(line, i, 2)
        if (blk) { if (c2 == "*/") { blk = 0; i += 2 } else i++; continue }
        if (bt)  { out = out c; if (c == "`") bt = 0; i++; continue }
        if (dq)  { out = out c; if (c == "\\") { out = out substr(line, i+1, 1); i += 2; continue }
                   if (c == "\"") dq = 0; i++; continue }
        if (c2 == "//") break
        if (c2 == "/*") { blk = 1; i += 2; continue }
        if (c == "`") { bt = 1; out = out c; i++; continue }
        if (c == "\"") { dq = 1; out = out c; i++; continue }
        if (c == "\047") { r = substr(line, i, 4); if (substr(r, 2, 1) == "\\") { out = out substr(line, i, 4); i += 4 } else { out = out substr(line, i, 3); i += 3 } continue }
        out = out c; i++ }
      print out }' "$1" 2>/dev/null
  }
  for m in ${obs_manifests[@]+"${obs_manifests[@]}"}; do
    base=$(basename "$m")
    mp=${m#./}; mdir=$(dirname "$mp")
    obs_this=0; obs_amb=0; obs_noread=0
    obs_esc=$(printf '%s' "$base" | sed 's/[][\.*^$+?(){}|]/\\&/g')
    obs_same=0
    for m2 in ${obs_manifests[@]+"${obs_manifests[@]}"}; do [[ "$(basename "$m2")" == "$base" ]] && obs_same=$((obs_same+1)); done
    # Candidate files: those that NAME the basename (fixed string, so `spans.yaml`
    # is not a regex); the real test is the literal check below.
    while IFS= read -r tf; do
      # Belt and braces on the filename. `--include` is not honoured
      # identically by every grep on every machine -- ugrep matched
      # scripts/verify-standard.sh here for an --include='*_test.go' search --
      # and one non-Go path in the list makes the `go test` below fail with
      # "no Go files", turning a green contract into a red row for a reason
      # that has nothing to do with observability.
      [[ "$tf" == *_test.go ]] || continue
      d=$(dirname "$tf")
      # (1) a Go string literal that IS the manifest path -- comments excluded.
      obs_lits=$(obs_strip "$tf" | grep -oE "\"([^\"]*/)?${obs_esc}\"|\`([^\`]*/)?${obs_esc}\`" || true)
      obs_named=0
      while IFS= read -r lit; do
        [[ -n "$lit" ]] || continue
        lit=${lit#[\"\`]}; lit=${lit%[\"\`]}
        while [[ "$lit" == ./* || "$lit" == ../* ]]; do lit=${lit#./}; lit=${lit#../}; done
        if [[ "$lit" == "$base" ]]; then
          # bare name: must be unambiguous, or sit in the manifest's own directory
          if (( obs_same == 1 )) || [[ "${d#./}" == "$mdir" ]]; then obs_named=1; else obs_amb=1; fi
        elif [[ "/$mp" == *"/$lit" ]]; then obs_named=1; fi
      done <<<"$obs_lits"
      (( obs_named )) || continue
      # (2) SOME test file of that package (not necessarily this one) reads a file.
      obs_reads=0
      for pt in "$d"/*_test.go; do
        [[ -f "$pt" ]] || continue
        obs_body=$(obs_strip "$pt")
        if grep -qE 'os\.ReadFile|os\.Open|embed\.FS|ioutil\.ReadFile' <<<"$obs_body"; then obs_reads=1; break; fi
        if grep -qE '^[[:space:]]*//go:embed' "$pt" 2>/dev/null; then obs_reads=1; break; fi
      done
      (( obs_reads )) || { obs_noread=1; continue; }
      # And it must be a real Go package, asked of the toolchain rather than
      # inferred from the path.
      if go list "$d" >/dev/null 2>&1; then obs_readers+="$d"$'\n'; obs_this=1; fi
    done < <(grep -rlF ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} -- "$base" --include='*_test.go' . 2>/dev/null)
    # EVERY manifest owes a reader: one read manifest must not vouch for the rest.
    if [[ "$obs_this" != 1 ]]; then
      obs_unread+="$m"$'\n'
      if (( obs_noread )); then obs_why1="named but no _test.go in that package reads a file"
      elif (( obs_amb )); then obs_why1="named only by a bare basename that is ambiguous ($obs_same manifests share it): qualify the path"
      else obs_why1="no string literal names it outside comments"; fi
      obs_reasons+="$m ($obs_why1); "
    fi
  done
  obs_pkgs=$(printf '%s' "$obs_readers" | sort -u | sed '/^$/d')
  # The `go test` branch below leaves its package list UNQUOTED on purpose: the
  # inner printf builds a space-separated list and go test needs it as separate
  # arguments. Quoting would pass one argument named './a ./b' and the row would
  # fail on every multi-package repo. shellcheck cannot tell deliberate splitting
  # from accidental, so SC2046 is disabled -- and the directive sits HERE, in
  # front of the whole `if`, because one placed in front of an `elif` branch is a
  # PARSE ERROR (SC1123/SC1072/SC1073). Measured 2026-08-30: putting it on the
  # elif turned three clean files into three unparseable ones.
  # shellcheck disable=SC2046
  if [[ -n "$obs_unread" ]]; then
    row "observability-contract-checked" FAIL "manifest(s) read by no test: ${obs_reasons%; }"
  elif obs_out=$(go test -count=1 $(printf './%s ' $(printf '%s' "$obs_pkgs" | sed 's|^\./||')) 2>&1); then
    row "observability-contract-checked" PASS "${#obs_manifests[@]} manifest(s), each read by a test ($(grep -c . <<<"$obs_pkgs") package(s), green)"
  else
    # Prefer a file:line diagnostic, fall back to the first real error line --
    # "see go test output" is not evidence, and this row printed exactly that
    # while the actual cause was a non-package directory in the list.
    obs_why=$(grep -m1 -E '^[^[:space:]]+\.go:[0-9]+:' <<<"$obs_out" \
      || grep -m1 -E 'no Go files|cannot find|^FAIL|build failed' <<<"$obs_out" \
      || printf '%s' "$(tail -n1 <<<"$obs_out")")
    obs_ev=$(go_fail_evidence "$obs_out")
    row "observability-contract-checked" FAIL "the test(s) that read the manifest are RED: ${obs_why:-unknown}${obs_ev:+ | $obs_ev}"
  fi
fi
fi   # @shard-end

# Logs correlate, or they are a second system nobody can join to the first.
#
# In Go, `logger.Info(...)` DROPS the trace context: only the *Context variants
# read it. A service can be fully traced, exporting to Tempo, with dashboards
# and alerts, and still have zero correlated log lines -- and nothing fails,
# because every individual piece works. The ratio is the only tell.
#
# Conditional on the repo actually using slog: a repo on another logger, or on
# none, must not fail a row about slog. An absent denominator is NA, never PASS
# -- "0 of 0 call sites are wrong" is the vacuous pass this framework exists to
# refuse.
# imports_pkg <import-path> -> exit 0 when some Go file REALLY imports it.
#
# The slog rows were switched on by `grep -rql 'log/slog'`, which a COMMENT
# satisfies: falcon-xyz-perps-service has the string only in a doc comment
# (internal/shared/infrastructure/temporal/log.go:11, "...adapts zap to
# go.temporal.io's log.Logger, not log/slog"), logs through zap, and was failed
# for "no slog handler is constructed" -- a row about a logger it does not use.
# An import is a line whose ONLY content is the quoted path, optionally
# preceded by `import` and/or an alias, optionally followed by a comment.
imports_pkg() {
  local _re="^[[:space:]]*(import[[:space:]]+)?([A-Za-z_.][A-Za-z0-9_]*[[:space:]]+)?\"$1\"[[:space:]]*(//.*)?\$" _f
  # Candidate lines are then CONTEXT-checked: a bare quoted path also appears as an
  # element of a string-slice literal, which is not an import. Only `import "x"`
  # lines and lines inside an `import ( ... )` block count.
  while IFS= read -r _f; do
    awk -v re="$_re" '
      /^[[:space:]]*import[[:space:]]*\([[:space:]]*(\/\/.*)?$/ { inb=1; next }
      inb && /^[[:space:]]*\)/ { inb=0; next }
      $0 ~ re { if (inb || $0 ~ /^[[:space:]]*import[[:space:]]/) { found=1; exit } }
      END { exit !found }' "$_f" && return 0
  done < <(grep -rlE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} "$_re" --include='*.go' . 2>/dev/null)
  return 1
}
if imports_pkg 'log/slog'; then
  # The two counts are DISJOINT: `\.Info\(` requires the paren immediately
  # after the name, so it does not match `.InfoContext(`. An earlier version
  # of this row subtracted one from the other "to remove the overlap", which
  # drove the plain count negative on a fully-compliant repo and reported NA
  # -- a clean repo scoring as unmeasurable. Verified: `echo '.InfoContext('
  # | grep -cE '\.(Info)\('` is 0.
  #
  # --exclude, NOT a piped `grep -v '_test.go'`. With -o the output is the
  # match alone with no filename, so a downstream filename filter matches
  # nothing and silently counts every test file. That mistake made this row
  # report 80 call sites where the repo has 35, and flipped the handler row
  # below from FAIL to PASS on a handler that only a test constructs.
  # `\(([^)]|$)` -- NOT a bare `\(`. `err.Error()` is the error interface's
  # own method, not a log call, and a bare paren counts every one of them: in
  # the repo this row was built against, 7 of 15 `.Error(` hits were
  # `err.Error()`. That inflated the denominator and made a healthy level
  # distribution (7 error logs, 14 info, 11 warn) read as "more ERROR than
  # everything else combined". The discriminator is arguments: a log call
  # always has some, `err.Error()` never does. The `|$` arm keeps a call whose
  # arguments start on the NEXT line from being dropped.
  # Comment lines are dropped before counting. A repo that documents this very
  # rule -- "logger.Info(...) discards the trace context" -- would otherwise
  # have its own prose counted as a violation of it. Observed: a repo at 35 of
  # 35 compliant reported "35 of 36", the phantom being one sentence in a
  # comment. Harmless at that ratio, and a wrong FAIL at a closer one.
  # (A trailing comment on a code line still counts; that is rare enough to
  # accept, and erring toward counting is the safe direction for this row.)
  #
  # THE RECEIVER IS CHECKED, not just the method name. `status.Error(...)` is
  # the gRPC status constructor and `http.Error(w, ...)` writes an HTTP
  # response; neither is a log call, and both take arguments, so the
  # `err.Error()` fix above does not exclude them. This is that same
  # correction extended one step: the discriminator there was arity, here it
  # is who the method is called ON.
  #
  # GENERATED FILES ARE EXCLUDED. A generated gRPC stub carries one
  # `status.Error(codes.Unimplemented, ...)` per RPC in its
  # Unimplemented<Service>Server, so the false-positive count scales with the
  # size of the service's RPC surface -- a row that gets wronger as a service
  # grows. Measured on falcon-xyz-udf-service: the row reported "19 of 32 log
  # call sites drop the trace context" and NOT ONE of the 19 was a log call --
  # 13 were `status.Error`/`http.Error` in hand-written code and the rest were
  # generated stubs that multiplied when its proto went 2 -> 6 RPCs. The
  # service's 12 real log sites were all *Context variants: the property this
  # row protects was healthy, and the row said the opposite.
  #
  # `// Code generated ... DO NOT EDIT.` is Go's standard marker (go generate
  # convention, required near the top of the file). It is matched against the
  # first few lines captured into a VARIABLE rather than piped into `grep -q`
  # -- see this file's own probe-self row: a producer piped into a quiet grep
  # is the SIGPIPE-under-pipefail race that reports a match as a failure.
  # RECEIVER RULE (enforced on the _n_plain line below): a plain call counts
  # ONLY when its receiver is positively a logger -- an ALLOWLIST. The earlier
  # denylist (status|http|require|assert|t|...) kept missing names: measured on
  # falcon-xyz-scanning-service, ~51 `red.Error(` calls were a REDACTOR, not a
  # logger. A receiver (last identifier before the method) is a logger when it
  #   (a) is `slog` (the package), or
  #   (b) is conventionally named: log, logger, lg, l, slogger, logr, zl, sl, or
  #       ends in Log/Logger/log/logger (s.log, d.logger, deps.Log, reqLog), or
  #   (c) is declared IN THAT FILE as a logger: `x := slog.New|Default(`,
  #       `x := <anything>.With(`, or `x *slog.Logger` / `x *zap.Logger` (param,
  #       field, var).
  # The cost, stated: a logger held under an unconventional name and declared in
  # ANOTHER file is not counted, so the row can under-report; that is the safer
  # error than failing a healthy service on assertion/redactor/error-constructor
  # calls. Still counted: log.Info(, logger.Warn(, l.Error(, slog.Debug(, s.log.Info(.
  slog_plain=0
  slog_ctx=0
  while IFS= read -r _logf; do
    [[ -n "$_logf" ]] || continue
    _loghdr=$(head -n 5 "$_logf" 2>/dev/null)
    [[ "$_loghdr" == *"Code generated"*"DO NOT EDIT."* ]] && continue
    # TEST-SUPPORT FILES ARE NOT PRODUCTION LOG SITES, even without the _test.go
    # suffix. Measured on falcon-xyz-ledger-service@fcf29d9: 68 of the 75 "plain
    # log calls" were testify `require.Error(` in internal/.../contracttest/*.go
    # (package contracttest), so the row said "75 of 99 drop the trace context"
    # when 7 did. Two exclusions: a testdata/ path (the go tool ignores it), and
    # a package clause ending in `test`/`tests` (contracttest, e2etest, ...),
    # minus real English words that merely end that way. The receiver filter
    # below is the second line of defence for assertion calls in other files.
    case "$_logf" in */testdata/*) continue ;; esac
    _logpkg=$(grep -m1 -E '^package[[:space:]]+[A-Za-z0-9_]+' "$_logf" 2>/dev/null | awk '{print $2}')
    case "$_logpkg" in latest|attest|contest|protest) ;; *test|*tests) continue ;; esac
    _logdecl=$(grep -oE '[A-Za-z_][A-Za-z0-9_]*[[:space:]]*:?=[[:space:]]*(slog\.(New|Default)|[A-Za-z0-9_.]*\.With)\(|[A-Za-z_][A-Za-z0-9_]*[[:space:]]+\*?(slog|zap)\.Logger' "$_logf" 2>/dev/null | grep -oE '^[A-Za-z_][A-Za-z0-9_]*' | sort -u | tr '\n' '|')
    _logre="slog|log|logger|lg|l|slogger|logr|zl|sl|[A-Za-z0-9_]*([Ll]og|[Ll]ogger)"
    [[ -n "$_logdecl" ]] && _logre="$_logre|${_logdecl%|}"
    _logre="^($_logre)\\."
    _n_plain=$(grep -hE '\.(Info|Warn|Error|Debug)\(([^)]|$)' "$_logf" 2>/dev/null | grep -vE '^[[:space:]]*//' | grep -oE '[A-Za-z0-9_]*\.(Info|Warn|Error|Debug)\(([^)]|$)' | grep -cE "$_logre")
    # `-o | wc -l`, NEVER `grep -oc`. Combining -o and -c is NOT portable: BSD
    # grep (macOS, where this is usually developed) prints the number of
    # MATCHES, GNU/busybox grep (ubuntu-latest, where CI runs it) prints the
    # number of matching LINES. Measured on the two-calls-on-one-line case:
    # macOS 2, alpine 1. A gate whose count depends on which grep ran is a
    # gate that disagrees with itself across environments -- and it would have
    # undercounted the *Context side in CI only, inflating the plain:ctx ratio
    # and failing healthy repos on Linux while passing them on a laptop.
    _n_ctx=$(grep -hE '\.(Info|Warn|Error|Debug)Context\(' "$_logf" 2>/dev/null | grep -vE '^[[:space:]]*//' | grep -oE '\.(Info|Warn|Error|Debug)Context\(' | wc -l | tr -d ' ')
    slog_plain=$(( slog_plain + _n_plain ))
    slog_ctx=$(( slog_ctx + _n_ctx ))
  done < <(grep -rlE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} '\.(Info|Warn|Error|Debug)(Context)?\(' --include='*.go' --exclude='*_test.go' . 2>/dev/null)
  if (( slog_plain + slog_ctx == 0 )); then
    row "observability:logs_correlate" NA "slog is imported but no log call sites found"
  elif (( slog_ctx == 0 )); then
    row "observability:logs_correlate" FAIL "$slog_plain log call site(s), NONE using the *Context variants -- the trace context is dropped, so no log line can be joined to its span no matter what the exporter is configured to do"
  elif (( slog_plain > slog_ctx )); then
    row "observability:logs_correlate" FAIL "$slog_plain of $(( slog_plain + slog_ctx )) log call sites drop the trace context (only $slog_ctx use *Context) -- partial correlation is worse than none, because the lines that DO correlate make the gap invisible"
  else
    row "observability:logs_correlate" PASS "$slog_ctx of $(( slog_plain + slog_ctx )) log call sites carry the trace context"
  fi

  # A structured handler must actually be INSTALLED. slog.Default() is a text
  # handler writing to stderr; a repo can log diligently for months and emit
  # nothing a log store can parse into fields.
  # code_lines_only, for the same reason tracing-wired-in-prod needed it. This
  # was a bare `grep -rq`, so a COMMENT naming the constructor satisfied it.
  # Measured 2026-08-29 on an instantiated template: renaming every real handler
  # construction away and leaving only
  #
  #   // They are fanned out with the stdlib slog.NewMultiHandler rather than by
  #
  # still produced PASS "a slog handler is constructed, not left at the
  # default". The row's own reason for existing -- that a repo can log
  # diligently for months and emit nothing a log store can parse -- is exactly
  # what a comment-satisfied check lets through.
  #
  # -n so the output is `file:line:text` and code_lines_only can strip the
  # comment lines; -l would give filenames with nothing to filter.
  log_handler_sites=$(grep -rnE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'slog\.(New(JSON|Text)Handler|NewMultiHandler|SetDefault)' \
    --include='*.go' --exclude='*_test.go' . 2>/dev/null | code_lines_only | wc -l | tr -d ' ')
  if (( log_handler_sites > 0 )); then
    row "observability:log_handler_installed" PASS "a slog handler is constructed in $log_handler_sites non-comment line(s), not left at the default"
  else
    row "observability:log_handler_installed" FAIL "no slog handler is constructed anywhere -- slog.Default() emits unstructured text to stderr, so every structured field is lost before it reaches a log store"
  fi
elif imports_pkg 'go.uber.org/zap'; then
  # The repo logs through zap and never imports log/slog. The two slog rows
  # measure slog's *Context call sites and handler constructor; zap carries the
  # trace context through a context-bound logger helper whose name is a repo
  # decision this probe cannot derive, so a count here would be a guess. Say so
  # explicitly (NA, never PASS and never FAIL): an unprobed dimension is
  # reported as unprobed, not silently absent and not green.
  row "observability:logs_correlate" NA "zap: correlation not probed -- this repo imports go.uber.org/zap and not log/slog; the slog *Context check does not apply and no zap correlation helper is declared, so log/trace joinability is UNMEASURED here"
  row "observability:log_handler_installed" NA "zap: handler not probed -- this repo imports go.uber.org/zap and not log/slog; the slog handler check does not apply"
fi

# THE probe that catches the no-op-port trap: wiring lives in the entrypoints
# Look for the INJECTION SITE, not the identifier.
#
# This row used to match "Tracer|tracer|SpanFunc" anywhere under cmd/ and report
# "tracer injected". A tracer that is constructed and thrown away -- literally
# `tracer := New(...)` followed by `_ = tracer` -- matches that grep, compiles,
# and leaves every package-level span test green, because those tests build
# their own recording tracer and never touch cmd/. Demonstrated by removing
# every real SetTracer/interceptor call from a working service: the build stayed
# green, the whole test suite stayed green, and this row still said PASS.
#
# So the row that exists to catch "instrumented but never wired" was itself
# fooled by "constructed but never wired". Requiring a call site where the
# tracer is PASSED or ASSIGNED closes the demonstrated hole. It is still an
# existence check and cannot prove the wiring reaches production -- only a
# contract test exercising the entrypoint can -- and the evidence now says so
# instead of claiming "injected".
# --include='*.go' --exclude='*_test.go': a contract test living under cmd/ is
# GOOD -- it is the only thing that can prove the wiring end to end -- but it is
# not the wiring. Counting it here let a repo pass with every real injection
# commented out and only the test's own call sites remaining, which is how the
# first attempt at tightening this row was still fooled.
#
# DISTRIBUTED TRACING IS CONDITIONAL, and this row used to pretend otherwise.
# A queue consumer, a cron batch or a daemon with no inbound request boundary
# has nothing to join a trace TO: it can only satisfy a universal requirement
# by emitting root spans nothing will ever parent, which is precisely the
# 3132-traces-of-one-span failure the next row exists to catch, reached on
# purpose. So a ratified `distributed_tracing` decline turns this row NA --
# see dimensions.md §8 and mechanism-derivation.md §8, where the verdict is
# DERIVED from repo signals rather than asked.
#
# But the decline is not free, because an unexamined decline is how every
# other requirement in this framework gets escaped. The derivation's strongest
# signal is mechanically checkable: routes registered for paths that are not
# the operational surface. If the repo has any, the decline is CONTRADICTED by
# the code and this row FAILs rather than going quietly NA.
#
# The check is deliberately one-directional and the evidence says so. Presence
# of a non-operational route disproves the decline. ABSENCE proves nothing --
# routes built from config, a gateway the repo cannot see, or a protocol
# nobody greps for would all be missed -- so the NA states that it is a
# ratified decline the probe could not contradict, never that headlessness was
# verified.
#
# The pattern requires a "/-prefixed literal IN THE CALL (or a gRPC service
# registration), not a bare `.Handle(`: `errHandler.Handle(err)` is an
# ordinary method call, and a row that reds a correctly-declined headless
# service is a row somebody switches off -- the same false-positive lesson
# the mechanisms-driven row learned about inlining.
inbound_route_sites() {
  grep -rnE '\.(Handle|HandleFunc|GET|POST|PUT|PATCH|DELETE|Any|Route)\([^)]*"/|Register[A-Za-z0-9_]*Server\(' \
    --include='*.go' --exclude='*_test.go' cmd/ internal/ 2>/dev/null \
    | grep -vE 'healthhttp|pprofhttp|"/healthz|"/readyz|"/livez|"/startupz|"/metrics|"/debug/pprof'
}
# code_lines_only, and it is load-bearing. This was a raw grep, so a COMMENTED
# OUT tracer injection counted as wiring. Measured 2026-08-29 on an instantiated
# template: commenting out all ten tracer lines in cmd/unitsvc/main.go left this
# row reporting the same "3 tracer call-site(s)" and PASSING.
#
# That is the precise failure this dimension exists to refuse. The standard's
# own wording is "tracing wired in cmd/, not merely imported -- a tracer that is
# never injected is a no-op in production", and a commented-out injection is
# weaker still than an unused import. The helper was already used by the
# profiling row a few hundred lines below; this row simply never got it.
# ...and DEFINITIONS are not call sites. `[Tt]racer)` matched
# `func adaptTracer(tr observability.Tracer) app.SpanFunc {` -- a function
# declaration, which is the thing being wired, not the wiring.
#
# Measured 2026-08-29, with the one real injection removed and the build kept
# valid (`ledger.SetTracer(adaptTracer(tracer))` -> `_ = tracer; _ = adaptTracer`):
#
#   tracing-wired-in-prod   PASS  "1 tracer call-site(s)"   <- the definition
#   mechanisms-driven       PASS  "7/7 declared mechanism(s) survive linking"
#
# Both green with NO tracer wired at all. The second is not a backstop here:
# tracing is not one of its seven declared mechanisms, so this row's claim that
# "the mechanisms-driven row proves reachability properly" was false for the one
# dimension it was written about. That is the exact wording the standard uses --
# "tracing wired in cmd/, not merely imported; a tracer that is never injected
# is a no-op in production" -- failing on its own example.
# A tracer passed as ANY argument counts, not only the last: the final alternative
# matches `(obs.Tracer, obs.Meter)` / `, tracer, x`. It needs a `(` or `,` right
# before the identifier so `tracer, err := newTracer()` (a declaration that may be
# discarded) is NOT a call site.
# tracer_call_sites: the cmd/ lines where a tracer is PASSED or ASSIGNED. Match is
# case-INsensitive and plural-tolerant (and TracerProvider-tolerant) because real
# pass-throughs are idiomatic in all of those spellings: an unexported option
# `withTracers(deps.Tel.Tracers)`, a field `Tracers: tracers`, `TracerProvider: tp`,
# `tracers)` as an argument. The old case/plural-sensitive regex made a perps
# implementer rename an option to the exported `WithTracer` just to satisfy it.
# Still NOT a call site (so a decorative tracer still FAILs): `tp := NewTracerProvider()`
# + `_ = tp`, `tracer := x` (the `:=`/`var`/`=` LHS is dropped before matching), a
# `func` declaration, a `case tracer:` arm, a string literal ("init tracer: %w"),
# and any commented-out line, trailing `// ...` or `/* ... */` comment (one scanner
# strips literals and comments together, so a `//` inside a string is already gone).
tracer_call_sites() {
  # Literals and comments are removed BEFORE matching by ONE left-to-right scanner
  # per line (a `log.Fatalf("tracer: %v", err)` is prose, not wiring; neither is
  # `run(/* tracer: */ y)`). Sequential strip passes were order-dependent:
  # `q := '"'; c := C{URL: "http://h", Tracer: t}` lost its real site to the rune.
  # State: "..." (backslash escapes), `...` raw (spans lines), '...' rune
  # (escapes), /* */ block comment (spans lines), // line comment. Raw/block state
  # is carried across the lines of one file and reset per file. Then the LHS of a
  # declaration / multi-assign is dropped (`tp, tracer, err := setup()` declares,
  # it does not pass); `case tracer:` is a switch arm, not a field.
  # (No code_lines_only here: it would drop a `//`-leading line INSIDE a raw
  # string or block comment and desynchronise the state; the scanner blanks
  # whole-line comments itself.)
  grep -rn --include='*.go' --exclude='*_test.go' '' cmd/ 2>/dev/null \
    | awk '{
        if (!match($0, /^[^:]+:[0-9]+:/)) next
        pre = substr($0, 1, RLENGTH); c = substr($0, RLENGTH + 1)
        file = pre; sub(/:[0-9]+:$/, "", file)
        if (file != curfile) { curfile = file; raw = 0; blk = 0 }
        out = ""; n = length(c); i = 1
        while (i <= n) {
          ch = substr(c, i, 1); two = substr(c, i, 2)
          if (raw) { if (ch == "`") { raw = 0; out = out " " } i++; continue }
          if (blk) { if (two == "*/") { blk = 0; out = out " "; i += 2 } else i++; continue }
          if (two == "//") break
          if (two == "/*") { blk = 1; i += 2; continue }
          if (ch == "`") { raw = 1; i++; continue }
          if (ch == "\"" || ch == "\047") {
            q = ch; i++
            while (i <= n && substr(c, i, 1) != q) { if (substr(c, i, 1) == "\\") i++; i++ }
            i++; out = out " "; continue
          }
          out = out ch; i++
        }
        c = out
        c = tolower(c)
        if (c ~ /^[ \t]*func[ \t]/) next
        if (c ~ /^[ \t]*(case|default)([ \t]|:)/) next
        if (match(c, /:=/)) c = substr(c, RSTART + 2)
        else if (c ~ /^[ \t]*var[ \t][^=]*=/) sub(/^[ \t]*var[ \t][^=]*=/, "", c)
        else if (c ~ /^[ \t]*[a-z0-9_.,* \t]+=[^=]/) sub(/^[ \t]*[a-z0-9_.,* \t]+=/, "", c)
        if (c ~ /(set|with)tracers?(provider)?\(/ || c ~ /tracers?(provider)?:([^=]|$)/ || c ~ /interceptor\(.*tracer/ || c ~ /tracers?(provider)?\)/ || c ~ /[(,][ \t]*[a-z0-9_.]*tracers?(provider)?,/ || c ~ /[(,][ \t]*[a-z0-9_.]*tracers?(provider)?\(\)[ \t]*[,)]/) print pre c
      }'
}
tracer_sites=$(tracer_call_sites | wc -l | tr -d ' ')

# THE SECOND WIRING SHAPE: a process-wide TracerProvider instead of a threaded
# tracer.
#
# `tracer_sites` above looks for a tracer THREADED through constructors --
# `hub.SetTracer(...)`, `WithTracer(...)`, `Tracer:` in a struct literal. That
# is one of the two ways OTel is used. The other installs a GLOBAL provider once
# at boot -- `otel.SetTracerProvider(tp)` inside a setupTracing() the entrypoint
# calls -- and then instruments with otelhttp/otelgrpc, which read the global.
# Nothing is ever passed to anything, so the threading grep counts zero sites and
# the row fell through to "cmd/ names a tracer but never passes or assigns it".
#
# Measured on clc-bitgo-marketdata, where that verdict is FALSE:
# cmd/api/main.go calls setupTracing(ctx, "mds-api") and keeps its shutdown func,
# obs.SetupTracing calls otel.SetTracerProvider(tp) plus SetTextMapPropagator,
# and serve() wraps the whole router in otelhttp.NewHandler. The tracing is
# wired; only the pattern was unrecognised.
#
# This false positive is expensive out of proportion to itself. It is the SAME
# dimension that was just gated on clc-binance-marketdata, WHERE THE HOLE WAS
# REAL -- and a row that reds a correctly-wired service is a row people learn to
# discount, which is exactly how the genuinely-unwired one gets waved through.
# Same lesson the mechanisms-driven row learned about inlining, in the other
# direction.
#
# TWO signals, both required, because either alone is fooled:
#   - cmd/ KEEPS the result of a tracing bootstrap call (the shutdown func), not
#     merely names one -- the same assignment discipline the threaded shape
#     needed, so a helper that is defined and never called does not count; and
#   - the codebase actually installs the global provider in non-test code, so a
#     `setupTracing` that configures nothing does not count either.
#
# Like the branch above this is an EXISTENCE check over the entrypoints: it
# cannot prove the call is reached in production, and the evidence says so
# rather than claiming "installed".
global_tp_install=$(grep -rn --include='*.go' --exclude='*_test.go' \
  'otel\.SetTracerProvider(' cmd/ internal/ pkg/ 2>/dev/null | code_lines_only | wc -l | tr -d ' ')
# The callee must be a BOOTSTRAP -- a verb (setup/init/new/start/configure/...)
# next to "trac", in either order: `setupTracing(...)` or `tracing.New(...)`.
#
# The first version of this pattern accepted any assigned call whose name
# contained "trac", and mutation testing caught it before it shipped: deleting
# both `tracingShutdown, err := setupTracing(ctx, ...)` calls from cmd/ left the
# row GREEN at 2 sites, because `if err := tracingShutdown(shutdownCtx)` -- the
# leftover USE of the handle -- still matched. A row that survives the deletion
# of the thing it checks is decoration, which is the exact defect this row was
# being fixed for.
cmd_tracing_boot=$(grep -rnE --include='*.go' --exclude='*_test.go' \
  '^[[:space:]]*[A-Za-z_][A-Za-z0-9_,[:space:]]*(:=|=)[[:space:]]*(([A-Za-z0-9_]+\.)?([Ss]etup|[Ii]nit|[Nn]ew|[Ss]tart|[Cc]onfigure|[Bb]ootstrap|[Ee]nable|[Ii]nstall|[Pp]rovide)[A-Za-z0-9_]*[Tt]rac[A-Za-z0-9_]*|[A-Za-z0-9_]*[Tt]rac[A-Za-z0-9_]*\.([Ss]etup|[Ii]nit|[Nn]ew|[Ss]tart|[Cc]onfigure|[Bb]ootstrap|[Ee]nable|[Ii]nstall|[Pp]rovide)[A-Za-z0-9_]*)\(' \
  cmd/ 2>/dev/null | code_lines_only | wc -l | tr -d ' ')
# THE THIRD SHAPE: a LIBRARY installs the global provider. A shared module
# (falcon-xyz-go `telemetry.New`) calls otel.SetTracerProvider inside ITS
# repo, so `global_tp_install` above counts zero here although the service is
# traced end to end (measured on falcon-xyz-ledger-service: cmd/ledger/main.go
# `obs, err := observability.New(...)`, a local wrapper over telemetry.New, and
# `obs.Tracer, obs.Meter)` passed on). Two signals, both required:
#   - cmd/ KEEPS the result of a telemetry/observability bootstrap call
#     (`x, err := observability.New(` / `telemetry.Setup(`), and
#   - non-test code imports a telemetry/tracing/otelx package from OUTSIDE this
#     module -- the only place a provider this repo never installs can come from.
# Existence only, like the shapes above: the library's behaviour is not read, so
# the evidence says "assumed installed by the library", never "installed".
lib_mod=$(awk '/^module[[:space:]]/ {print $2; exit}' go.mod 2>/dev/null)
cmd_lib_boot=$(grep -rnE --include='*.go' --exclude='*_test.go' \
  '^[[:space:]]*[A-Za-z_][A-Za-z0-9_,[:space:]]*(:=|=)[[:space:]]*(telemetry|observability|otelx|tracing)\.([Nn]ew|[Ss]etup|[Ii]nit|[Ss]tart|[Bb]ootstrap)[A-Za-z0-9_]*\(' \
  cmd/ 2>/dev/null | code_lines_only | wc -l | tr -d ' ')
ext_telemetry_import=$(grep -rhE --include='*.go' --exclude='*_test.go' \
  '^[[:space:]]*([A-Za-z_]+[[:space:]]+)?"[^"]+/(telemetry|tracing|otelx)"' cmd/ internal/ pkg/ 2>/dev/null \
  | grep -vF "\"${lib_mod:-@@no-module@@}/" | wc -l | tr -d ' ')
# Named only in the evidence, never required: a gRPC-only service uses otelgrpc,
# a worker neither, and demanding one of them would red a correct repo for the
# transport it happens to speak.
global_tp_instr=$(grep -rn --include='*.go' --exclude='*_test.go' \
  'otelhttp\.New\|otelgrpc\.\|otelgin\.\|otelecho\.\|otelfiber\.' cmd/ internal/ pkg/ 2>/dev/null | code_lines_only | wc -l | tr -d ' ')
# `${x:+...}` fires on the STRING "0", so the first draft of the evidence read
# "with 0 instrumentation site(s) reading that global" -- a clause asserting
# something over a count of nothing, which is the evidence-free-PASS shape the
# row() guard exists to catch, smuggled in as prose. Zero is worth SAYING, not
# hiding: a global provider nobody instruments against creates no spans through
# it. Not a FAIL, because a repo can call otel.Tracer("x").Start directly and
# reding it would be a new false positive of exactly the kind being fixed here.
if (( ${global_tp_instr:-0} > 0 )); then
  global_tp_instr_note=", with $global_tp_instr otelhttp/otelgrpc instrumentation site(s) reading that global"
else
  global_tp_instr_note=", but NO otelhttp/otelgrpc instrumentation site reading that global was found — if nothing else calls otel.Tracer(...).Start directly, the installed provider creates no spans"
fi
if declined "distributed_tracing"; then
  n_inbound=$(inbound_route_sites | wc -l | tr -d ' ')
  if (( n_inbound > 0 )); then
    row "tracing-wired-in-prod" FAIL "$SPEC declines distributed_tracing, but the code registers $n_inbound route(s) outside the health/metrics/pprof surface — e.g. $(inbound_route_sites | head -1 | cut -c1-120). A decline of fact that the fact contradicts is the escape this framework refuses; re-derive per mechanism-derivation.md §8 or narrow the decline"
  else
    row "tracing-wired-in-prod" NA "ratified decline in $SPEC and the probe found no route registered outside the health/metrics/pprof surface to contradict it — this is a decline it could not disprove, NOT a verification that work never arrives with a caller's context. Correlation ids and EGRESS injection are still owed; only the inbound extraction half is declined"
  fi
elif [[ "${tracer_sites:-0}" -gt 0 ]]; then
  # The evidence string says what was OBSERVED and what it does not prove.
  #
  # Three attempts at this row were fooled in turn: matching the identifier
  # anywhere (a discarded `_ = tracer` passes), counting call sites (a contract
  # test's own calls pass), and excluding tests (a helper function that is
  # defined but never called passes). A grep can establish that wiring code
  # EXISTS; it cannot establish that it RUNS. Claiming "injected" was the defect
  # -- the row asserted more than it measured, which is the same failure it was
  # written to catch one level down.
  row "tracing-wired-in-prod" PASS "$tracer_sites tracer call-site(s) in non-test cmd/ code — call sites only, function declarations excluded. NOT proven here: that a span is ever emitted at runtime. And mechanisms-driven does NOT cover this -- tracing is not among its declared mechanisms, so an earlier version of this sentence pointed at a backstop that does not exist for this dimension"
elif (( ${global_tp_install:-0} > 0 && ${cmd_tracing_boot:-0} > 0 )); then
  row "tracing-wired-in-prod" PASS "GLOBAL TracerProvider shape: $cmd_tracing_boot non-test cmd/ line(s) keep the result of a tracing bootstrap call, and $global_tp_install non-test otel.SetTracerProvider( call site(s) install the provider they read$global_tp_instr_note — existence only, same as the threaded shape above: this proves the wiring EXISTS in the entrypoints, not that it is reached in production; only a contract test exercising the entrypoint can"
elif (( ${cmd_lib_boot:-0} > 0 && ${ext_telemetry_import:-0} > 0 )); then
  row "tracing-wired-in-prod" PASS "LIBRARY-installed TracerProvider shape: $cmd_lib_boot non-test cmd/ line(s) keep the result of a telemetry/observability bootstrap call and non-test code imports $ext_telemetry_import telemetry package(s) from outside this module, which is ASSUMED to install the global provider (not read here). NOT proven here: that the library installs it, or that a span is ever emitted at runtime"
elif grep -rql "Tracer\|tracer\|SpanFunc" cmd/ 2>/dev/null; then
  row "tracing-wired-in-prod" FAIL "cmd/ names a tracer but never passes or assigns it — constructed and discarded is a no-op in production"
else
  grep -rql "StartSpan" --include='*.go' internal/ 2>/dev/null \
    && row "tracing-wired-in-prod" FAIL "spans instrumented but NO tracer in cmd/ — no-op in production" \
    || row "tracing-wired-in-prod" FAIL "no tracing at all"
fi

# A span is not a trace. Spans that cannot be PARENTED are 3132 traces of one
# span each, and every existing check passes on them.
#
# This was measured, not imagined. A repo with a correctly wired tracer, spans
# reaching the backend with full fidelity, RecordError firing in production on
# exactly the declared condition, and a green contract test, had:
#
#   tempo_distributor_spans_received_total  3132
#   tempo_ingester_traces_created_total     3132
#
# One trace created per span received, process-wide. Nothing was joinable to
# anything. A traceparent sent with a real request produced HTTP 404 for that
# trace id -- the header was silently dropped.
#
# The tracing-wired row cannot see this: the tracer IS wired and IS reachable,
# so it passes. mechanisms-driven cannot see it either, for the same reason.
# The defect is SEMANTIC -- the same shape as a lag metric derived from work
# done, which is correct only while nothing is wrong.
#
# What is mechanically checkable is the precondition: a service that starts
# spans and also talks to anything else needs a propagator installed and
# context injected on the way out, or a trace can never cross a process
# boundary. Absence of all of it is proof; presence is only a signal, so the
# PASS says so rather than claiming the traces are actually joined.
# Span detection must cover BOTH shapes: a house abstraction named StartSpan,
# and the raw OTel SDK's `tracer.Start(...)`. Matching only the first skipped
# the whole row -- silently -- for any repo using the SDK directly, which is
# the more common case. Caught by testing the row against a scratch module
# that used the SDK and got no output at all.
#
# DELIBERATELY NOT gated on the `distributed_tracing` decline above, and the
# asymmetry is the point. That decline is about the INBOUND extraction half --
# whether work arrives carrying a caller's context. EGRESS injection is owed
# by anything that makes an outbound call, headless or not: a batch job that
# writes to another system and drops the context truncates the trace of
# everything downstream of it. See mechanism-derivation.md §8's three-part
# table, where only the middle part is derived.
if grep -rqlE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'StartSpan|otel\.Tracer\(|TracerProvider|trace\.Tracer' \
     --include='*.go' --exclude='*_test.go' . 2>/dev/null; then
  egress=$(grep -rlE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'http\.NewRequest|http\.Client|\.Publish\(|PublishMsg\(|grpc\.Dial|NewClient\(' \
            --include='*.go' --exclude='*_test.go' . 2>/dev/null | wc -l | tr -d ' ')
  prop=$(grep -rlE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'SetTextMapPropagator|propagation\.|otelhttp|otelgrpc|traceparent|\.Inject\(|\.Extract\(' \
            --include='*.go' --exclude='*_test.go' . 2>/dev/null | wc -l | tr -d ' ')
  if (( egress == 0 )); then
    row "observability:trace_propagation" NA "spans are emitted but this service makes no outbound calls -- nothing to propagate to"
  elif (( prop == 0 )); then
    row "observability:trace_propagation" FAIL "spans are emitted and $egress file(s) make outbound calls, but NOTHING installs a propagator or injects trace context -- every span is a root, so the backend stores one trace per span and no request can be followed across a boundary"
  else
    row "observability:trace_propagation" PASS "$prop file(s) carry propagation machinery alongside $egress egress site(s) -- present, which is necessary; that traces are actually PARENTED is provable only by a test that asserts a child span's parent, or by reading the backend"
  fi
fi

# --- 13b. mechanisms are DRIVEN, not merely present ------------------------
#
# The strongest pattern this framework has found, and the one it kept missing.
# Four separate times, in a repo passing every other gate, a mechanism was
# fully implemented, unit-tested green, and CALLED BY NOTHING:
#
#   * a tracer instrumented with a passing span-contract test, never
#     constructed in cmd/ -- every span went nowhere;
#   * operational counters implemented and tested, never wired into the
#     metrics surface -- the series read 0 in production while the underlying
#     value climbed, so a derived lag went NEGATIVE: a healthy-looking
#     impossible number rather than a crash;
#   * a durable outbox constructor, tested, absent from the composition root,
#     which wired the in-memory form instead;
#   * an outbox Reconcile with passing tests and no caller, so a journaled
#     entry whose sink was down stayed pending for the life of the process.
#
# A mechanism nothing calls is indistinguishable from one that does not exist
# -- except that it passes its own tests, so the suite reports it as covered.
# That makes it WORSE than absent.
#
# HOW THIS IS PROBED, and why it is not another keyword grep. Every previous
# attempt at this class of check read SOURCE, and source cannot answer it: a
# grep for the constructor's name matches a comment, a discarded assignment, a
# helper that is itself never called, and the mechanism's own tests. This row
# reads the LINKED BINARY instead. Go's linker eliminates code unreachable
# from main, so a symbol's PRESENCE in the shipped artifact is evidence that
# production reaches it, and its absence is proof that nothing does.
#
# Verified empirically before this row was written: on the template,
# `store.OpenDurable` resolved to 1 symbol while wired and 0 after the call
# site was replaced with the in-memory constructor (the exact shape of defect
# three), and `Outbox.Reconcile` -- which nothing calls -- was already absent.
# A unit test cannot satisfy this check, because `go test` links a different
# binary that this row never inspects.
#
# THAT SECOND MEASUREMENT NO LONGER HOLDS, and the correction matters more
# than the original claim. The template later converted *Outbox to an
# interface (healthhttp.OutboxHealth), and Go's linker retains the ENTIRE
# METHOD SET of a type that reaches an interface -- so `Outbox.Reconcile`
# became present in the binary with still no caller, and this row went GREEN
# on a template whose reconcile loop did not exist. Measured on that binary:
#
#   1002fe8f0 T ….store.(*Outbox).Reconcile      (present, uncalled)
#
# So the two halves of this row are NOT symmetric, and the asymmetry is the
# thing to remember:
#
#   ABSENCE is still proof. Nothing reaches it.
#   PRESENCE is proof only for a symbol the linker COULD have eliminated.
#
# The precise rule, measured after a first draft of this comment overstated it:
# the linker retains the methods an INTERFACE REQUIRES, not every method a type
# has. So a method is weak evidence only when it sits in the method set of some
# interface its receiver reaches -- `Outbox.Reconcile` did, and stayed present
# with no caller at all; `(*rederivableSet).canRederive` did not, and vanished
# the moment its call site went away, making it honest evidence after all.
#
# This row cannot tell those apart without type information it does not have,
# so it flags EVERY method form as weak. That is the right conservative
# default, and it will sometimes be unfair to a declaration that is fine.
# Naming a package-level function removes the question entirely.
#
# Therefore: DECLARE THE CALLER, NOT THE CALLEE. Name the loop function that
# drives the mechanism (`main.reconcileLoop`), which belongs to no interface
# and is eliminated the moment its goroutine is deleted, rather than the
# method it calls. The row below flags a declared symbol in method form for
# exactly this reason.
#
# The first draft of this row also reported the template's TRACER as unwired,
# which was wrong: the compiler had inlined the constructor. See the build
# flags below. A row that cries wolf is a row somebody disables, so the false
# positive mattered more than the true ones.
#
# THE LIMIT, stated because a gate that overclaims is the defect this file
# exists to catch: the linker retains every method of an interface a program
# actually uses, since dynamic dispatch could reach any of them. So a method
# that is never called but belongs to a used interface WILL survive and this
# row will pass it. Plain functions and methods outside any used interface are
# eliminated precisely. That covers all four defects above; it is not a
# universal reachability proof, and it is not claimed as one.
# Gated to `static` (see SHARDING): it links every ./cmd binary, and no later
# row reads anything it defines.
if shard_run static; then   # @shard-begin static
if [[ -z "$(driven_keys)" ]]; then
  row "mechanisms-driven" FAIL "no driven: block in $SPEC -- every mechanism the service declares must name the symbol that proves production reaches it, or nothing distinguishes an implemented mechanism from a dead one"
else
  # A DIRECTORY, not a file. `go build -o <file> ./cmd/...` fails outright with
  # "cannot write multiple packages to non-directory" the moment a repo has more
  # than one cmd/ binary -- which is most of them. The row then reported the
  # wiring as unprovable for a reason that had nothing to do with the wiring,
  # and it did so in EVERY multi-binary repo, including both repos this standard
  # was developed against. Building into a directory and reading every binary in
  # it is what the row always meant.
  driven_bin="${TMPDIR:-/tmp}/prod-driven-$$"
  mkdir -p "$driven_bin"
  # Two build flags, both load-bearing.
  #
  # No -s/-w: this row needs the symbol table, which is exactly what those
  # strip.
  #
  # -gcflags=all=-l disables INLINING, and without it this row reports false
  # positives that would get it switched off within a week. A small function
  # that production really does call can be inlined into its caller, and an
  # inlined symbol is absent from the table in exactly the same way an
  # eliminated one is -- nm cannot tell you which happened.
  #
  # RE-MEASURED 2026-08-20 on the current template, because the original
  # citation named a symbol that has since been renamed and a second one whose
  # "no caller" half stopped being true. A stale measurement in a comment is
  # the same defect as a stale line number in a doc: it still LOOKS like
  # evidence.
  #
  #   observability.InstallPropagation   inlining ON: 0 symbols   OFF: 1
  #   observability.NewTracer            inlining ON: 1 symbol    OFF: 1
  #
  # InstallPropagation is genuinely called -- from NewTracer, which is called
  # at cmd/<SERVICE>/main.go:110 -- and is small enough that the compiler
  # inlines it away entirely. With inlining left on, this row would report a
  # WIRED mechanism as ELIMINATED-BY-LINKER, which is the false positive that
  # gets a row switched off within a week. NewTracer is too big to inline and
  # resolves either way, which is why one example is not enough to see this.
  if ! driven_build=$(go build -gcflags=all=-l -o "$driven_bin/" ./cmd/... 2>&1); then
    row "mechanisms-driven" FAIL "cannot build ./cmd/... so wiring is unprovable: $(grep -m1 -oE '[^ ]+\.go:[0-9]+:[0-9]+: .*' <<<"$driven_build" | cut -c1-100)"
  else
    # Every binary in the directory: a mechanism wired into ONE entrypoint is
    # wired, and reading only the first would call it dead.
    driven_syms=$(find "$driven_bin" -type f -perm -u+x 2>/dev/null \
                  | while IFS= read -r b; do go tool nm "$b" 2>/dev/null; done)
    d_total=0; d_ok=0; d_missing=""
    while IFS= read -r dk; do
      [[ -n "$dk" ]] || continue
      d_total=$((d_total+1))
      dsym="$(driven_symbol "$dk")"
      if [[ -z "$dsym" ]]; then
        d_missing="${d_missing} ${dk}:no-symbol-declared"
      # The symbol must END the nm line. A substring match is not enough, and
      # the failure it admits is the worst kind: swapping a real constructor
      # for a no-op one leaves the ORIGINAL name matching as a PREFIX of the
      # replacement, so the row passes a service whose mechanism was just
      # disabled.
      #
      # Caught by mutation, on a template that then had `observability.New`
      # and `observability.NewNoop` -- neither symbol exists there any more,
      # so this is recorded as the HISTORY it is rather than as a measurement
      # someone could re-run. The shape is what generalises: any Foo / FooNoop,
      # Open / OpenInMemory, Real / RealDisabled pair reproduces it, and
      # anchoring to end-of-line makes them the distinct symbols they are.
      elif grep -qE "[ /.]$(printf '%s' "$dsym" | sed 's/[][\.*^$(){}?+|/]/\\&/g')\$" <<<"$driven_syms"; then
        d_ok=$((d_ok+1))
        # Method form -- `pkg.(*Type).Method` or `pkg.Type.Method`. Collected
        # so the PASS text can say its evidence is weaker for these. See the
        # asymmetry note above: the linker keeps a type's whole method set
        # once that type reaches an interface, so presence stops proving a
        # caller. This is how a template with NO reconcile loop scored green.
        # A `case` rather than a regex, deliberately: the ERE form of this
        # (`\.\(\*?…\)\.`) fails to compile in bash's engine with
        # "repetition-operator operand invalid", and a pattern that silently
        # never matches would make this whole caveat decorative -- which is
        # the defect the caveat is about.
        case "$dsym" in
          *"("*")."*)  d_methods="${d_methods:-} ${dk}(${dsym})" ;;  # pkg.(*T).M
          *.*.*)       d_methods="${d_methods:-} ${dk}(${dsym})" ;;  # pkg.T.M
        esac
      else
        d_missing="${d_missing} ${dk}(${dsym}):ELIMINATED-BY-LINKER"
      fi
    done < <(driven_keys)
    rm -rf "$driven_bin"
    if (( d_total == 0 )); then
      row "mechanisms-driven" FAIL "driven: block parsed to zero entries -- a check of nothing must never read as clean"
    elif [[ -n "$d_missing" ]]; then
      row "mechanisms-driven" FAIL "$((d_total-d_ok))/$d_total declared mechanism(s) are NOT reachable from main:${d_missing}"
    else
      # A declared symbol in METHOD form (`pkg.(*Type).Method` or
      # `pkg.Type.Method`) is weak evidence: if Type reaches any interface,
      # the linker retains its whole method set and presence proves nothing
      # about callers. Name the caller instead. Reported, not failed -- the
      # declaration may still be correct, and a row that FAILED here would
      # punish repos whose mechanism genuinely has no wrapper.
      if [[ -n "${d_methods:-}" ]]; then
        row "mechanisms-driven" PASS "$d_ok/$d_total declared mechanism(s) survive linking from ./cmd/... -- WEAK for:${d_methods}. Those are methods; if the receiver type reaches an interface the linker keeps the whole method set, so presence does not prove a caller. Declare the function that DRIVES the mechanism instead"
      else
        row "mechanisms-driven" PASS "$d_ok/$d_total declared mechanism(s) survive linking from ./cmd/... -- production reaches each"
      fi
    fi
  fi
fi
fi   # @shard-end

# --- 14. security: RUN the scanners ---------------------------------------
# A vulnerability count is a property of the TOOLCHAIN, not of this code, so a
# row that prints a number without naming the Go version is not a measurement.
# Measured 2026-08-23 on clcsolutions/okx-marketdata, SAME TREE:
#   go1.26.0 -> 22 called | go1.26.5 -> 6 called | go1.26.6 -> 0 called.
# Two different readers of that surface BOTH got it wrong -- one reported "6"
# (its laptop's version), one concluded "false alarm" (0 under the newest).
# The number that matters is the one under the toolchain CI INSTALLS, and these
# repos derive that from go.mod's literal and feed it to setup-go. So the row
# names what ran AND flags a mismatch with what go.mod pins: a local scan on a
# different toolchain does not describe what ships.
# Lifted into a FUNCTION for the same reason extract_real_tag was: the selftest
# asserts it directly. Counts workflows that DEFINE the job or invoke it with a
# real `uses:`, never files that merely MENTION the string -- a comment naming
# secret-scan used to flip this row to PASS with nothing wired.
count_secret_scan_workflows() {   # <workflows-dir> -> count
  # THE COMMENT MUST BE STRIPPED BEFORE MATCHING, not merely anchored away.
  #
  # The `^` anchor only rejects a comment that owns its LINE. It does nothing
  # about a TRAILING one, and `.*secret-scan` happily reaches across into it:
  #
  #   - uses: actions/checkout@v4  # secret-scan runs in ci.yaml, not here
  #
  # is a real `uses:` line for a DIFFERENT action, and it was counted as a
  # secret-scan mechanism. A file that says in prose that it does NOT scan was
  # scored as scanning -- the reading is exactly inverted. Reported by
  # agatticelli on kraken-marketdata#11.
  #
  # Found at the reconciliation merge (2026-08-26) and worth recording HOW,
  # because it is the argument for merging tests and code from different
  # branches instead of picking one: the fixture that catches this came from
  # fix/registry-gate-block-scalars-and-template-rot, the implementation came
  # from fix/probe-defects-and-shared-selftest, and NEITHER BRANCH HAD BOTH.
  # The test passed on its own branch (no implementation to run) and the
  # implementation passed on its own branch (no fixture with a trailing
  # comment). Only together do they go red.
  #
  # grep_x, which strips comment bodies before matching, is the fix the rest of
  # this file already uses for the same class -- sbom, artifact-provenance,
  # ci-runs-integration-lane and changed-line-coverage all had this defect.
  grep_x '^[[:space:]]*-?[[:space:]]*uses:.*secret-scan|^[[:space:]]+secret-scan:' "$1" 2>/dev/null | wc -l | tr -d ' '
}

# A ROW THAT LOOKS FOR A MARKER MUST LOOK AT WHAT THE FILE DOES, NOT AT WHAT IT
# SAYS ABOUT ITSELF. This exact defect has now been repaired FIVE times in this
# file -- artifact-provenance, secret-scan-all-triggers, ci-runs-integration-lane,
# and then sbom and changed-line-coverage -- and every one of the first three
# fixes landed on one row while a sibling a few lines away kept the bug. Two of
# those siblings were caught in review, on the branch whose whole subject was
# this class.
#
# Patching row six the same way would be the same mistake a sixth time, so the
# stripping is a FUNCTION and the rows call it. A new row that greps for a
# marker either calls this or is wrong by construction.
#
# `#` comment bodies are stripped: YAML, Makefiles and shell all use it. `#`
# inside a quoted string is not honoured, deliberately -- a marker that appears
# ONLY inside such a string is vanishingly rare beside the failure this
# prevents, and for a gate the safe direction is FAIL.
#
# Only files that matched at all are re-read, so this costs one extra pass over
# the few files that already hit.
# NOTA DE LA RECONCILIACION (2026-08-26): aca habia una SEGUNDA definicion de
# grep_x, identica a la de arriba salvo que su bucle de flags NO cortaba en `--`.
# La trajo fix/probe-block-scalars-and-comment-stripping y la de arriba viene de
# fix/probe-defects-and-shared-selftest; como cada rama la inserto en un punto
# distinto del archivo, git mergeo LAS DOS sin marcar conflicto. En bash gana la
# ULTIMA, asi que la version activa era la debil y `grep_x -- '-fuzz=' $wf` se
# comia `--` y `-fuzz=` como flags: devolvia vacio y ci-runs-fuzz reportaba
# "NO workflow invokes any of them" en cualquier repo que fuzzee directo.
# Reproducido antes de borrarla, sobre un workflow que SI fuzzea:
#   debil  -> []                (+ "grep: --: No such file or directory")
#   fuerte -> [.../pr.yaml]
# Un merge limpio que compila no es un merge que gatea: esto no genero ni un
# conflicto. Se elimino la duplicada y quedo la que maneja `--`.

toolchain_note() {
  local ran pinned
  ran=$(go env GOVERSION 2>/dev/null || echo "unknown")
  pinned=$(awk '/^go [0-9]/{print "go"$2; exit}' go.mod 2>/dev/null || echo "")
  if [[ -n "$pinned" && "$ran" != "$pinned" ]]; then
    printf '(ran under %s, but go.mod pins %s -- CI installs the PINNED one, so this count may not describe what ships)' "$ran" "$pinned"
  else
    printf '(under %s)' "$ran"
  fi
}

# Gated to `static` (see SHARDING): a whole-module call-graph analysis, and
# no later row reads anything it defines.
if shard_run static; then   # @shard-begin static
if [[ -x "$(gobin)/govulncheck" ]] || have govulncheck; then
  vout=$(PATH="$(gobin):$PATH" govulncheck ./... 2>&1)
  # govulncheck has TWO clean phrasings and the difference is not cosmetic: a
  # module with non-stdlib dependencies gets "Your code is affected by 0
  # vulnerabilities", while one with none at all gets "No vulnerabilities
  # found." A match on only the first turns every zero-dependency module — the
  # exact shape of a freshly scaffolded service — into a FAIL whose evidence
  # string is EMPTY, because the count grep finds nothing either. An
  # evidence-free FAIL is the worst output this probe can produce: it names no
  # defect, so the only available "fix" is to soften the probe.
  #
  # Verified empirically against govulncheck v1.7.0 on 2026-08-17: a module with
  # a vulnerable-but-uncalled indirect dependency printed the "affected by 0"
  # form, and a module with no non-stdlib dependencies at all printed "No
  # vulnerabilities found." Both are clean verdicts; only the phrasing differs.
  if grep -qE "affected by 0 vulnerabilities|No vulnerabilities found" <<<"$vout"; then
    row "vuln-scan" PASS "govulncheck: 0 called vulnerabilities $(toolchain_note)"
  elif found=$(grep -m1 -E 'affected by [0-9]+ vulnerabilit' <<<"$vout"); then
    # The count alone says "go read the scan"; the IDs are the finding.
    vuln_ids=$(grep -oE '^Vulnerability #[0-9]+: GO-[0-9]+-[0-9]+' <<<"$vout" | grep -oE 'GO-[0-9]+-[0-9]+' | sort -u | paste -sd' ' -)
    row "vuln-scan" FAIL "$found${vuln_ids:+ [$vuln_ids]} $(toolchain_note)"
  else
    # Neither a clean verdict nor a count: the scanner did not complete (module
    # resolution, network, toolchain). That is an unproven gate, not a clean one.
    row "vuln-scan" FAIL "govulncheck produced no verdict — gate unproven: $(head -1 <<<"$vout")"
  fi
else row "vuln-scan" FAIL "govulncheck not installed — gate unproven"; fi
fi   # @shard-end

# lockfile_makefile_regen <regen-ere>: print "N: line" for each Makefile recipe
# line matching <regen-ere> (outside comments) whose target is REACHABLE.
# Roots: the first non-dot target (make's default), targets named
# all/default/build/test/check/ci/verify/lint/release/install (plus -suffixed
# variants such as check-fast), and any target a workflow passes to `make`.
# Edges: prerequisites, and `$(MAKE) X` / `make X` inside a recipe. Transitive.
# Names followed by -, _ or / (check-fast, test/all) count as roots too; so does
# a `.DEFAULT_GOAL := x`. Roots are seeded from EVERY rule name (tgt[]), not only
# from targets with an edge, so `test:\n\tgo mod tidy` is a root. Multi-name rules
# (`a b: c`) give every name the recipe and the prerequisites. A `\` continuation
# on a rule line is joined. Simple on purpose: no variable expansion, no include.
# Exit status is awk's: a non-zero status means the Makefile was NOT analysed.
lockfile_makefile_regen() {
  [[ -f Makefile ]] || return 0
  local _wf=() _f
  for _f in .github/workflows/*.y*ml; do [[ -f "$_f" ]] && _wf+=("$_f"); done
  awk -v pat="$1" '
    function addroot(t) { if (t != "" && !(t in root)) { root[t] = 1 } }
    function tok_targets(rest, from,   n, i, a) {
      sub(/[;&|].*$/, "", rest); n = split(rest, a, /[ \t]+/)
      for (i = 1; i <= n; i++) if (a[i] != "" && a[i] !~ /^-/ && a[i] !~ /[=$]/) edges(from, a[i])
    }
    function edge(f, t) { adj[f] = adj[f] " " t }
    function scan_make(line, from,   rest) {
      rest = line
      while (match(rest, /(\$\(MAKE\)|\$\{MAKE\}|(^|[ \t;&|])make)[ \t]+/)) {
        rest = substr(rest, RSTART + RLENGTH)
        if (from == "") { tmp = rest; sub(/[;&|].*$/, "", tmp); n2 = split(tmp, b, /[ \t]+/); for (j = 1; j <= n2; j++) if (b[j] != "" && b[j] !~ /^-/ && b[j] !~ /[=$]/) addroot(b[j]) }
        else tok_targets(rest, from)
      }
    }
    function edges(fs, t,   nn, z, w) { nn = split(fs, w, " "); for (z = 1; z <= nn; z++) edge(w[z], t) }
    FILENAME != "Makefile" { l = $0; sub(/#.*/, "", l); scan_make(l, ""); next }
    acc != "" { $0 = acc $0; acc = "" }
    !/^\t/ && /\\[ \t]*$/ { sub(/\\[ \t]*$/, " "); acc = $0; next }
    /^(override[ \t]+)?\.DEFAULT_GOAL[ \t]*[:?+]*=/ { l = $0; sub(/#.*/, "", l); sub(/^[^=]*=[ \t]*/, "", l); sub(/[ \t].*$/, "", l); addroot(l); next }
    /^\t/ {
      l = $0; sub(/#.*/, "", l)
      if (cur == "") next
      scan_make(l, cur)
      if (l ~ pat) { nrec++; recn[nrec] = FNR; rect[nrec] = $0; recg[nrec] = cur }
      next
    }
    /^[A-Za-z0-9_.\/%][^\t:=]*:([^=]|$)/ {
      l = $0; sub(/#.*/, "", l); i = index(l, ":"); names = substr(l, 1, i - 1); rest = substr(l, i + 1)
      sub(/^:/, "", rest)
      inl = ""; j = index(rest, ";"); if (j) { inl = substr(rest, j + 1); rest = substr(rest, 1, j - 1) }
      sub(/\|.*$/, "", rest)
      n = split(names, nm, /[ \t]+/); cur = ""
      for (k = 1; k <= n; k++) {
        if (nm[k] == "" || nm[k] ~ /^\./) continue
        cur = cur " " nm[k]; tgt[nm[k]] = 1
        if (first == "") first = nm[k]
        m = split(rest, pr, /[ \t]+/)
        for (q = 1; q <= m; q++) if (pr[q] != "" && pr[q] !~ /[$%]/) edge(nm[k], pr[q])
      }
      if (inl != "" && cur != "") { scan_make(inl, cur); if (inl ~ pat) { nrec++; recn[nrec] = FNR; rect[nrec] = $0; recg[nrec] = cur } }
      next
    }
    /^[^\t#]/ { cur = "" }
    END {
      addroot(first)
      for (t in tgt) if (t ~ /^(all|default|build|test|check|ci|verify|lint|release|install)([-_\/].*)?$/) addroot(t)
      for (r in root) { if (!(r in seen)) { seen[r] = 1; queue[++qn] = r } }
      for (qi = 1; qi <= qn; qi++) { n = split(adj[queue[qi]], a, " "); for (i = 1; i <= n; i++) if (!(a[i] in seen)) { seen[a[i]] = 1; queue[++qn] = a[i] } }
      for (x = 1; x <= nrec; x++) { gn = split(recg[x], gg, " "); for (y = 1; y <= gn; y++) if (gg[y] in seen) { printf "%d:%s\n", recn[x], rect[x]; break } }
    }
  ' ${_wf[@]+"${_wf[@]}"} Makefile
}

# --- dependency lockfile: committed AND not regenerated in CI ---------------
#
# tier-policy: `dependency_currency.lockfile: committed_and_ci_enforced`, whose
# comment already names the mechanism -- "--frozen-lockfile / --locked /
# -mod=readonly, not regenerated in CI". Second key off policy-coverage's
# known-unscored work list; its demo is dependency-confusion-demo.
#
# COMMITTED is the easy half and the useless half on its own. A lockfile that CI
# regenerates before building pins nothing: the build resolves whatever the
# registry serves that morning, which is precisely the window a confusion or
# substitution attack needs, and the committed file sits there looking like a
# guarantee. So the row asks both questions and fails the second one loudly.
#
# WHAT IT CANNOT PROVE: that the pinned versions are current, or that the
# registry served what the hash says. `vuln-scan` answers the first from the
# other side; the second is what artifact provenance is for.
_lock_files=""
for _lf in go.sum package-lock.json yarn.lock pnpm-lock.yaml Cargo.lock poetry.lock uv.lock Gemfile.lock composer.lock; do
  [[ -f "$_lf" ]] && _lock_files="${_lock_files} $_lf"
done
_lock_files="${_lock_files# }"

# A manifest with no lockfile beside it is the failure; a repo with neither is
# a repo with no third-party dependencies to pin.
_dep_manifest=""
for _dm in go.mod package.json Cargo.toml pyproject.toml Gemfile composer.json; do
  [[ -f "$_dm" ]] && _dep_manifest="${_dep_manifest} $_dm"
done
_dep_manifest="${_dep_manifest# }"

if [[ -z "$_dep_manifest" ]]; then
  row "dependency-lockfile" NA "no dependency manifest in this repo, so there is no resolution to pin"
elif [[ -z "$_lock_files" ]]; then
  row "dependency-lockfile" FAIL "declares dependencies ($_dep_manifest) but commits no lockfile -- every build resolves afresh against whatever the registry serves"
else
  # Regeneration in CI, in command position. `grep -v '#'` first so a comment
  # explaining why the repo does NOT run `go mod tidy` is not read as running
  # it -- the comment-as-code defect three rows were fixed for on 2026-08-29.
  # Workflows: any executable occurrence counts (CI itself ran it). Makefile:
  # only a recipe REACHABLE from what CI or the default build path runs counts
  # (see lockfile_makefile_regen); a standalone developer `tidy:` target that
  # nothing depends on is not the build rewriting the lockfile.
  _regen_pat='(go mod tidy|go get -u|npm install|yarn install|pnpm install|bundle update|cargo update|poetry update)'
  _mk_bad=""
  _mk_out=$(lockfile_makefile_regen "$_regen_pat" 2>/dev/null) || _mk_bad=1
  _regen=$( { grep -hnE "^[^#]*${_regen_pat}" .github/workflows/*.y*ml 2>/dev/null
              [[ -n "$_mk_out" ]] && printf '%s\n' "$_mk_out"; } \
           | grep -vE 'frozen-lockfile|--locked|npm ci|--frozen' | head -2 | tr '\n' ' ')
  _regen_dev=""
  _dev_hits=""
  if [[ -z "$_regen" && -z "$_mk_bad" ]]; then
    _dev_hits=$(grep -E "^[^#]*${_regen_pat}" Makefile 2>/dev/null | grep -vE 'frozen-lockfile|--locked|npm ci|--frozen')
  fi
  if [[ -n "$_dev_hits" ]]; then
    _regen_dev=" (a regenerating Makefile target exists but is developer-only: nothing CI or the build path runs reaches it)"
  fi
  if [[ -n "$_mk_bad" && -z "$_regen" ]]; then
    row "dependency-lockfile" FAIL "lockfile committed ($_lock_files) but could not analyse Makefile (awk failed) -- whether the build regenerates it is unproven"
  elif [[ -n "$_regen" ]]; then
    row "dependency-lockfile" FAIL "lockfile committed ($_lock_files) but CI/Makefile REGENERATES it: $(printf '%s' "$_regen" | cut -c1-110) -- a lockfile the build rewrites pins nothing"
  else
    # Enforcement: explicit flag, or a toolchain whose default is readonly.
    _enforced=$(grep -rhoE 'mod=readonly|--frozen-lockfile|--locked|npm ci|--frozen' \
                  .github/workflows/*.y*ml Makefile 2>/dev/null | sort -u | tr '\n' ',' | sed 's/,$//')
    _gover=$(grep -m1 -oE '^go [0-9]+\.[0-9]+' go.mod 2>/dev/null | awk '{print $2}')
    if [[ -n "$_enforced" ]]; then
      row "dependency-lockfile" PASS "lockfile committed ($_lock_files) and enforced explicitly in CI ($_enforced); nothing regenerates it${_regen_dev}"
    elif [[ -n "$_gover" ]] && awk -v v="$_gover" 'BEGIN{split(v,a,".");exit !(a[1]>1||(a[1]==1&&a[2]>=16))}'; then
      row "dependency-lockfile" PASS "lockfile committed ($_lock_files), nothing in CI regenerates it, and go $_gover defaults to -mod=readonly so the build cannot silently rewrite it${_regen_dev}"
    else
      row "dependency-lockfile" FAIL "lockfile committed ($_lock_files) and nothing regenerates it, but NOTHING ENFORCES readonly either -- no --frozen-lockfile/--locked/-mod=readonly and no toolchain default to lean on, so a build that resolves differently would not be refused"
    fi
  fi
fi

# --- chaos engineering: experiments DECLARED, with hypothesis and abort --------
#
# tier-policy: `chaos_engineering: { production_experiments: required,
# steady_state_hypothesis: required_per_experiment, abort_path:
# required_and_rehearsed, cadence: declared }`. Demo: chaos-steady-state-demo.
#
# I had this filed as "needs the template to ship a kind cluster in every PR",
# and that was wrong about what the policy asks. It asks for experiments to be
# DECLARED -- each with the hypothesis it would falsify, the abort path, and a
# cadence. That is a document, checkable statically. Nothing here requires
# infrastructure in a pull request.
#
# A steady-state hypothesis is what separates an experiment from an outage you
# scheduled: without one, "we killed a pod and nothing looked wrong" is a story,
# not a measurement. And the policy's own words on the abort: "an unenforced
# blast radius is an intention, not a property".
_chaos_file=$(ls chaos/experiments.y*ml verification/chaos/experiments.y*ml 2>/dev/null | head -1)
if declined "chaos_engineering"; then
  row "chaos-experiments-declared" NA "ratified decline in $SPEC"
elif [[ -z "$_chaos_file" ]]; then
  row "chaos-experiments-declared" FAIL "no chaos/experiments.yaml and no ratified decline -- the policy wants experiments DECLARED (hypothesis, abort path, cadence), which is a document, not infrastructure; a service with nothing to experiment on yet should say so in $SPEC"
elif ! command -v python3 >/dev/null 2>&1; then
  row "chaos-experiments-declared" FAIL "python3 unavailable, so $_chaos_file could not be parsed -- unparsed is not declared"
elif ! py_yaml_ok; then
  row "chaos-experiments-declared" FAIL "$PYYAML_MISSING_MSG"
else
  _chaos_out=$(python3 -c '
import sys, yaml
p = sys.argv[1]
try:
    d = yaml.safe_load(open(p).read()) or {}
except Exception as e:
    print("FAIL|%s is unparseable: %s" % (p, str(e).replace("\n"," ")[:90])); raise SystemExit(0)
exps = d.get("experiments") if isinstance(d, dict) else None
if not isinstance(exps, list) or not exps:
    print("FAIL|%s declares no `experiments:` list -- a file with no experiment declares no chaos" % p); raise SystemExit(0)
bad = []
for i, e in enumerate(exps):
    if not isinstance(e, dict):
        bad.append("entry %d is not a mapping" % i); continue
    name = e.get("name") or "entry %d" % i
    for k, why in (("steady_state_hypothesis", "no hypothesis -- an experiment with nothing to falsify is a scheduled outage"),
                   ("abort_path", "no abort path -- an unenforced blast radius is an intention, not a property")):
        if not e.get(k):
            bad.append("%s: %s" % (name, why))
if not d.get("cadence"):
    bad.append("no top-level `cadence:` -- continuous, scheduled, or the once it was run and written up")
if bad:
    print("FAIL|%d experiment(s) declared, %d problem(s): %s" % (len(exps), len(bad), "; ".join(bad[:2])))
else:
    print("PASS|%d experiment(s) declared, each with a steady-state hypothesis and an abort path, cadence %r" % (len(exps), d.get("cadence")))
' "$_chaos_file" 2>&1)
  case "${_chaos_out%%|*}" in
    PASS) row "chaos-experiments-declared" PASS "${_chaos_out#*|}" ;;
    *)    row "chaos-experiments-declared" FAIL "${_chaos_out#*|}" ;;
  esac
fi

# --- delivery: progressive, with a rehearsed rollback -------------------------
#
# tier-policy: `delivery: { progressive: required, analysis:
# automated_plus_invariant_gates, rollback: artifact_repin, rehearsed: required,
# human_ack_before_full }`. Demo: canary-abort-demo.
#
# Same correction as chaos above: this asks the repo to DECLARE how it ships and
# how it goes back, not to run a canary in CI. `rehearsed: required` is the
# clause that matters -- a rollback nobody has performed is a paragraph, and the
# one time you need it is the worst time to discover that.
if declined "delivery"; then
  row "delivery-progressive" NA "ratified decline in $SPEC"
else
  _dlv=$(spec_field delivery strategy)
  _dlv_rb=$(spec_field delivery rollback)
  _dlv_reh=$(spec_field delivery rehearsed)
  if placeholder_value "$_dlv"; then
    row "delivery-progressive" FAIL "no delivery.strategy in $SPEC and no ratified decline -- how this service reaches production is a property of the service, not of the pipeline that happens to carry it"
  elif placeholder_value "$_dlv_rb"; then
    row "delivery-progressive" FAIL "delivery.strategy is '$_dlv' but no delivery.rollback declared -- a way forward with no way back is a one-way door"
  elif placeholder_value "$_dlv_reh"; then
    row "delivery-progressive" FAIL "delivery.rollback is '$_dlv_rb' but delivery.rehearsed is undeclared -- policy says rehearsed: required, and a rollback nobody has performed is a paragraph"
  else
    row "delivery-progressive" PASS "strategy '$_dlv', rollback '$_dlv_rb', rehearsed '$_dlv_reh'. NOT proven here: that the rehearsal happened recently or against this version -- the declaration is the gate, the freshness is a judgement"
  fi
fi

# --- SAST, and it must BLOCK ---------------------------------------------------
#
# tier-policy: `sast_specialized: { mode: required, scope:
# declared_untrusted_input_surface, blocking: required }`. Eighth key off
# policy-coverage's known-unscored work list.
#
# TWO QUESTIONS, and the second is the one that gets skipped. Is a SAST tool
# wired at all, and does its failure STOP THE MERGE? A scanner in a
# `continue-on-error` lane is a report, and this repo's whole argument is that a
# report nobody is forced to read is not a gate. The vuln-scan row already
# carries the same requirement for govulncheck, for the same reason and after
# the same mistake.
#
# It is a different class from govulncheck beside it: govulncheck asks whether
# this code CALLS a known-vulnerable dependency function, SAST asks whether this
# code contains the flaw itself. A repo with only the first is scanning other
# people's code.
# COMMENTS STRIPPED FIRST, and I earned this line the hard way twice over. The
# detection was a bare grep, so a COMMENT naming the tool satisfied it -- and
# the comment that satisfied it was the one directly above, the paragraph
# explaining that a report is not a gate. Measured 2026-08-29 by deleting the
# gosec job from the workflow: two mentions remained, both in my own prose, and
# the row stayed PASS with no scanner wired at all.
#
# Sixth occurrence of this shape in my own code in one session. Writing about a
# confusion is not immunity to it; it is the condition under which you stop
# checking for it.
_sast_tool=$(sed -E 's/[[:space:]]*#.*$//' .github/workflows/*.y*ml Makefile 2>/dev/null \
             | grep -hoiE 'gosec|semgrep|codeql|bandit|brakeman|snyk[[:space:]]+code' \
             | tr '[:upper:]' '[:lower:]' | sort -u | head -1)
if [[ -z "$_sast_tool" ]]; then
  row "sast-blocking" FAIL "no SAST tool wired anywhere in CI or the Makefile -- govulncheck asks whether this code CALLS a known-vulnerable dependency function; nothing here asks whether the code contains the flaw itself"
else
  # Is the job that runs it allowed to fail without stopping the merge?
  _sast_soft=$(awk -v t="$_sast_tool" '
    BEGIN{IGNORECASE=1; job=""; soft=0}
    /^[[:space:]]{2}[A-Za-z0-9_-]+:[[:space:]]*$/ { job=$1; sub(/:$/,"",job); jsoft[job]=0 }
    /continue-on-error:[[:space:]]*true/ { if (job!="") jsoft[job]=1 }
    $0 ~ t { if (job!="" && jsoft[job]==1) found=1 }
    END{ print (found ? "soft" : "") }' .github/workflows/*.y*ml 2>/dev/null | grep -c soft || true)
  if (( _sast_soft > 0 )); then
    row "sast-blocking" FAIL "$_sast_tool runs inside a continue-on-error job -- a scan whose failure does not stop the merge is a report, and the policy says blocking: required"
  else
    row "sast-blocking" PASS "$_sast_tool wired in CI and not inside a continue-on-error job. NOT proven here: that its ruleset is adequate for this repo's untrusted input surface -- the tool running is the gate, the rules are a judgement"
  fi
fi

# --- write surface authn ------------------------------------------------------
#
# tier-policy: `write_surface_authn: required_or_declined`, with the policy's own
# reasoning beside it -- "a surface that ACCEPTS WORK needs a credential or a
# ratified decline naming who may reach it. Read-only health/metrics endpoints
# are exempt; anything that mutates is not, and 'it only binds to loopback'
# stops being true the moment a container publishes the port."
#
# Sixth key off policy-coverage's known-unscored work list.
#
# code_lines_only on BOTH scans, for the reason four rows were fixed on
# 2026-08-29: a comment reading "we deliberately expose no POST endpoint" must
# not be read as exposing one, and a comment mentioning bearer tokens must not
# be read as checking them.
if declined "write_surface_authn"; then
  row "write-surface-authn" NA "ratified decline in $SPEC naming who may reach the write surface"
else
  _ws=$(grep -rnE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'MethodPost|MethodPut|MethodPatch|MethodDelete|\.(Post|Put|Patch|Delete)\(' \
          --include='*.go' --exclude='*_test.go' . 2>/dev/null | code_lines_only | wc -l | tr -d ' ')
  if (( _ws == 0 )); then
    row "write-surface-authn" NA "no write surface: nothing outside tests registers a mutating HTTP method, so there is no work to authenticate"
  else
    _authn=$(grep -rnEi ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'Authorization|Bearer |VerifyClientCert|ClientAuth|mTLS|middleware.*[Aa]uth|[Aa]uthenticat' \
               --include='*.go' --exclude='*_test.go' . 2>/dev/null | code_lines_only | wc -l | tr -d ' ')
    if (( _authn > 0 )); then
      row "write-surface-authn" PASS "${_ws} mutating handler registration(s) and ${_authn} authentication site(s) in non-test code"
    else
      row "write-surface-authn" FAIL "${_ws} mutating handler registration(s) and NO authentication anywhere in non-test code, and no ratified decline in $SPEC -- a surface that accepts work with no credential is reachable by whoever reaches the port, and 'it only binds to loopback' stops being true the moment a container publishes it"
    fi
  fi
fi

wf=".github/workflows"
if [[ -d $wf ]]; then
  # --- the CI definitions themselves must be VALID -------------------------
  # This probe exists because of a real outage, and it is the one check that
  # provably cannot live inside CI. A job missing `steps:` makes the whole
  # workflow file invalid, and GitHub's response is not a red job: it creates a
  # zero-second failed run with NO jobs and NO check runs, so the PR reports
  # "no checks reported", every required context stays unfulfilled forever, and
  # nothing turns red to explain why. Every other gate in this file was green
  # while the repo had no presubmit at all. An unrunnable gate is indis-
  # tinguishable from a passing one unless something OUTSIDE it looks.
  if have actionlint || [[ -x "$(gobin)/actionlint" ]]; then
    # Self-hosted runner labels are unknown to actionlint. Ignore ONLY that
    # rule: on the real defect its 8 label warnings buried the one line that
    # mattered, which is how the syntax error shipped in the first place.
    # ZERO WORKFLOW FILES IS ITS OWN ANSWER. Named before running the linter,
    # because actionlint on an unexpanded glob fails with a message carrying no
    # `file.yaml:L:C:` diagnostic, the extraction below then matched nothing,
    # and the row printed a bare "FAIL" with EMPTY evidence. Measured
    # 2026-08-29 by moving the three workflows aside. A verdict with no reason
    # is the shape row()'s own guard exists to refuse, reached by a route that
    # guard could not see.
    _wf_n=$(ls "$wf"/*.y*ml 2>/dev/null | wc -l | tr -d ' ')
    if (( _wf_n == 0 )); then
      row "workflow-definitions-valid" FAIL "no workflow files in $wf -- there is nothing to validate, and a lane that defines no workflows runs no checks at all, which is the failure mode this row exists for (an invalid workflow yields ZERO checks, never a red one)"
    elif alout=$(PATH="$(gobin):$PATH" actionlint -ignore 'label ".+" is unknown' "$wf"/*.y*ml 2>&1); then
      row "workflow-definitions-valid" PASS "actionlint clean on ${_wf_n} workflow file(s)"
    else
      # Prefer the first real diagnostic; fall back to the raw output rather
      # than emitting an empty reason when actionlint fails some other way.
      _al_why=$(grep -m1 -E '\.ya?ml:[0-9]+:[0-9]+:' <<<"$alout")
      [[ -n "$_al_why" ]] || _al_why="actionlint exited non-zero with no file:line diagnostic: $(head -2 <<<"$alout" | tr '\n' ' ' | cut -c1-200)"
      row "workflow-definitions-valid" FAIL "$_al_why"
    fi
  else row "workflow-definitions-valid" FAIL "actionlint not installed — CI definitions unvalidated, and an invalid one yields NO checks at all"; fi

  # Counted FILES THAT MENTION the string, not workflows that run the job -- so a
  # comment naming secret-scan flipped this row to PASS with nothing wired. Caught
  # 2026-08-23 on kraken-marketdata: a comment added by the very branch installing
  # the standard turned this row FAIL -> PASS. A checker cannot tell a citation
  # from a tombstone unless it is made to look for the mechanism, so this now
  # requires a job DEFINITION (`secret-scan:`) or a real `uses:` invocation.
  sc=$(count_secret_scan_workflows "$wf")
  (( sc >= 2 )) && row "secret-scan-all-triggers" PASS "in $sc workflows" || row "secret-scan-all-triggers" FAIL "only $sc workflow(s) — PR-only is the known gap"
  # PARSED BY yq, NOT BY A REGEX, and not by PyYAML either. Measured on
  # clc-ci-medium (binance-marketdata#26, job 97552813207): the runner has no
  # PyYAML, so the first version of this row reported
  # `FAIL  PyYAML unavailable ... went UNCHECKED` -- correct behaviour, and
  # useless as a gate. `yq` is a Go binary pinned and installed by the same
  # `go install ...@version` step that already brings actionlint and
  # govulncheck into this job, so it costs no new kind of dependency. The
  # LOGIC then runs on python3 + the `json` stdlib, which is always present.
  #
  # Fails CLOSED on a missing parser. An "I could not check" that renders as
  # PASS is the failure mode this whole file exists to prevent.
  # THE PROGRAM LIVES IN A MARKED HEREDOC so the selftest can lift it out and
  # run it over scratch fixtures instead of restating its logic -- the same
  # shape `non-vacuity-selftest.sh` already uses for the PYNV block, and for the
  # same reason: a selftest that reimplements the parser tests the copy, not the
  # thing that runs. It is assigned to a variable rather than piped directly so
  # stdin stays free for the yq output the program actually reads.
  _sbom_py="$(cat <<'PYSBOM'

import sys, json

# Which reusable workflow touches WHICH artifact. Read from the sources at
# clcsolutions/ci@main, not inferred from job names -- an earlier version of
# this check listed sbom-scan.yaml as an image consumer and reported a defect
# that does not exist:
#
#   sbom.yaml:52        downloads ${artifact-name}-image, uploads -sbom
#   sbom-scan.yaml:80   downloads ${artifact-name}-sbom   <-- NOT the image
#   image-push.yaml:55  downloads ${artifact-name}-image
#   image-push.yaml:144 DELETES   ${artifact-name}-image
#
# So the ordering invariant binds `sbom` and `push`, and says nothing about
# `sbom-scan`, which reads a different artifact entirely. Whether the deploy
# should ALSO wait on the vulnerability scan is a policy question, not a race.
#
# LIMIT, stated rather than implied: this map is a SNAPSHOT. Swept
# clcsolutions/ci@main 2026-08-24 -- image-push.yaml:145 is the only artifact
# deletion in ALL 27 reusable workflows there, and image-push.yaml:55 plus
# sbom.yaml:52 are the only `-image` consumers. (I had grepped six workflows;
# fd1az re-derived it across all 27 independently, which is the number that
# belongs here.) A NEW deleting workflow added later would be invisible to this
# row. The row is scoped per
# workflow FILE, which is correct because artifacts are per-run: a job in
# pr.yaml cannot consume an artifact a job in ci.yaml deleted.
# ORG-SPECIFIC DATA, INJECTED — not baked in. Until 2026-08-29 these two maps
# were literals naming one organisation's reusable workflows, inside a file
# VENDORED into every repo this framework scaffolds, against the rule the
# README states for the whole suite: no artifact names an org, repo, team or
# channel. A repo on different CI could never satisfy a row written about
# somebody else's pipeline.
#
# They now come from the environment, so the org fact lives in config.sh where
# every other org fact lives. UNSET IS NOT EMPTY: with no map injected the
# ordering invariant is UNKNOWABLE, and the row says so and returns NA rather
# than inventing a verdict — a check with no inputs must never report clean.
import os
def _load_map(var, default):
    raw = os.environ.get(var, "").strip()
    if not raw:
        return default, False
    out = {}
    for pair in raw.split(","):
        if ":" not in pair:
            continue
        k, v = pair.split(":", 1)
        out[k.strip()] = v.strip()
    return out, True

# The defaults describe THIS framework's own template, which produces its SBOM
# from an inline step and deletes no artifact — the honest zero-config answer.
CONSUMES, _c_injected = _load_map("PROD_SBOM_CONSUMES", {})
DELETES,  _d_injected = _load_map("PROD_SBOM_DELETES",  {})

any_consumer = False
any_deleter  = False
# _saw_reusable: did ANY job delegate to a reusable workflow (`uses:` pointing at
# a .yaml/.yml in another repo or path)? It is what separates "this pipeline is
# built from workflows we were not taught to classify" -- unknowable, NA -- from
# "this pipeline is plain inline jobs and simply has no SBOM" -- knowable, FAIL.
# Without it the NA branch would excuse every repo that has no SBOM at all.
_saw_reusable = False
problems, proven = [], []

for raw in sys.stdin:
    raw = raw.rstrip("\n")
    if not raw or "\t" not in raw:
        continue
    fname, payload = raw.split("\t", 1)
    if payload.strip() == "PARSE_ERROR" or not payload.strip():
        problems.append("%s is unparseable" % fname)
        continue
    try:
        jobs = {j["job"]: j for j in json.loads(payload)}
    except Exception:
        problems.append("%s is unparseable" % fname)
        continue

    # AN INLINE SBOM JOB IS AN SBOM JOB. The map below names the reusable
    # workflows of ONE organisation's CI repo, and this row is vendored into
    # every repo the framework scaffolds -- so a repo that generates its SBOM
    # with an inline `syft` step, which is what this framework's OWN template
    # does, was invisible to it and the row reported "no job uses sbom.yaml" on
    # a tree that produces both CycloneDX and SPDX. Measured 2026-08-28 on a
    # freshly instantiated template. The ordering logic below is unchanged; it
    # simply stops being blind to the shape it does not recognise.
    #
    # The match is on the OUTPUT FORMAT flags rather than the word "sbom",
    # because `bash scripts/tests/sbom-ordering-selftest.sh` in the cheap-gate
    # job contains that word and produces nothing.
    def inline_sbom(name):
        st = (jobs[name].get("steps") or "").lower()
        return ("-o cyclonedx" in st) or ("-o spdx" in st) or ("cyclonedx-json=" in st) or ("spdx-json=" in st)

    def wf_of(name):
        u = jobs[name].get("uses") or ""
        # BOTH maps, not just CONSUMES. The deleter loop below asks
        # `wf_of(d) in DELETES`, so a wf_of that only ever returned CONSUMES
        # keys could never name a deleter: any_deleter stayed False and every
        # ordering fixture came back "no artifact-deleting job in the graph to
        # order against" -- a PASS, over the exact invariant the row exists to
        # check. Same defect as the unread _c_injected flag: a map loaded and
        # then unreachable.
        for w in CONSUMES:
            if w in u:
                return w
        for w in DELETES:
            if w in u:
                return w
        if inline_sbom(name):
            return "sbom.yaml"   # same ROLE in the ordering graph: it produces the SBOM
        return None

    def needs(name):
        n = jobs[name].get("needs") or []
        return [n] if isinstance(n, str) else list(n)

    def kind(name):
        # CONSUMES.get, never CONSUMES[w]: wf_of now also resolves DELETES keys,
        # and a job that only DELETES has no consumer-kind. Subscripting would
        # raise KeyError and kill the probe; .get returns None, which no `gone`
        # tuple can equal, so a deleter is correctly never counted as a reader
        # of the artifact it destroys.
        w = wf_of(name)
        if w is None or w not in CONSUMES:
            return None
        return (CONSUMES[w], jobs[name].get("art") or "")

    any_consumer |= any((wf_of(n) or "") == "sbom.yaml" for n in jobs)
    # A `uses:` that names a .yaml/.yml is a call into a reusable workflow. The
    # basename check keeps `uses: actions/checkout@v4` (a plain action, no file
    # extension) from counting -- every repo has those, and they say nothing
    # about whether the pipeline delegates its build to workflows we cannot see.
    for _n in jobs:
        _u = jobs[_n].get("uses") or ""
        if ".yaml@" in _u or ".yml@" in _u or _u.endswith(".yaml") or _u.endswith(".yml"):
            _saw_reusable = True

    for d in jobs:
        w = wf_of(d)
        if w not in DELETES:
            continue
        any_deleter = True
        gone = (DELETES[w], jobs[d].get("art") or "")
        seen, stack = set(), list(needs(d))
        while stack:                                   # transitive: an edge via
            x = stack.pop()                            # another job counts too
            if x in seen or x not in jobs:
                continue
            seen.add(x)
            stack.extend(needs(x))
        # THE SET BEFORE ITS MEMBERS. Checking "every consumer is ordered before
        # the deleter" says nothing when there are NO consumers: an empty set
        # satisfies the claim, so this row reached its PASS branch with an empty
        # `proven` and printed `PASS  SBOM ordered before the artifact deleter ()`
        # -- certifying ordering on a lane with no sbom job at all, while push
        # still deleted the image and shipped it to DOCR. Reported by agatticelli
        # and escalated by fd1az on binance-marketdata#26, and it is the same
        # shape as the textual row this check replaced: green over a measurement
        # it never made.
        same = [c for c in jobs if c != d and kind(c) == gone]
        if not same:
            problems.append(
                "%s: %r deletes the %s artifact and ships it, but NO job in this workflow reads it -- nothing inventories what is deployed"
                % (fname, d, gone[0]))
            continue
        for c in same:
            if c in seen:
                proven.append("%s before %s" % (c, d))
            else:
                problems.append(
                    "%s: %r downloads the %s artifact that %r DELETES, and is not in its needs"
                    % (fname, c, gone[0], d))

if not any_consumer and not _c_injected and _saw_reusable:
    # THE PROMISED NA, WHICH DID NOT EXIST. _c_injected and _d_injected were
    # assigned and then never read: the comment above says "UNSET IS NOT EMPTY:
    # with no map injected the ordering invariant is UNKNOWABLE, and the row
    # says so and returns NA", and the code fell straight through to the FAIL
    # below instead. A comment describing behaviour that is not there is worse
    # than no comment, because the next reader stops looking.
    #
    # Three conditions, and all three are needed:
    #   not any_consumer -- no producer was recognised;
    #   not _c_injected  -- and nobody told us what a producer looks like HERE;
    #   _saw_reusable    -- and the pipeline is built from reusable workflows
    #                       we therefore cannot classify.
    #
    # Without the third, a repo with plain inline jobs and genuinely no SBOM at
    # all would get NA instead of the FAIL it has earned. With it, NA means
    # exactly "you are on a CI whose conventions this probe was not told", which
    # is the case 346b659 set out to stop answering with somebody else's facts.
    print("NA|the SBOM ordering invariant is UNKNOWABLE here: this pipeline is built from reusable workflows, and PROD_SBOM_CONSUMES was not injected, so the probe cannot tell which of them produces an SBOM. Set it in config.sh (format: sbom.yaml:sbom,sbom-scan.yaml:sbom) to get a real verdict -- an uninjected map is not evidence of a missing SBOM")
elif not any_consumer:
    print("FAIL|no job PRODUCES an SBOM -- neither a reusable sbom workflow nor an inline step emitting -o cyclonedx / -o spdx. The word may appear in comments or in a selftest filename; neither generates anything")
elif problems:
    print("FAIL|" + "; ".join(problems[:2]))
elif not any_deleter:
    print("PASS|SBOM job present; no artifact-deleting job in the graph to order against")
elif not proven:
    print("FAIL|an artifact-deleting job exists but nothing was proven ordered before it -- no evidence to report")
else:
    print("PASS|SBOM ordered before the artifact deleter (%s)" % ", ".join(sorted(set(proven))[:3]))
PYSBOM
)"
  if command -v yq >/dev/null 2>&1; then
    sbom_v="$(
      for _f in "$wf"/*.yml "$wf"/*.yaml; do
        [ -e "$_f" ] || continue
        printf '%s\t' "$(basename "$_f")"
        yq -o=json -I=0 '[.jobs // {} | to_entries[] | {"job": .key, "uses": (.value.uses // ""), "needs": (.value.needs // []), "art": (.value.with."artifact-name" // ""), "steps": ((.value.steps // []) | tostring)}]' "$_f" 2>/dev/null || printf 'PARSE_ERROR'
        printf '\n'
      done | python3 -c "$_sbom_py"
    )"
  else
    sbom_v="FAIL|yq not installed -- the SBOM ordering invariant went UNCHECKED (pin it with go install github.com/mikefarah/yq/v4, as this job already does for actionlint)"
  fi
  # An empty verdict means the pipeline itself failed to run. Treat that as a
  # FAIL for the same reason: unchecked is not passed.
  [ -n "$sbom_v" ] || sbom_v="FAIL|the sbom probe produced no verdict -- the ordering invariant went UNCHECKED"
  row "sbom" "${sbom_v%%|*}" "${sbom_v#*|}"
  # Match only real attestation mechanisms, never the English word "provenance"
  # (it appears in benchmark baseline headers — that was a false PASS before).
  # Strip comments before matching: an earlier version PASSed on a comment
  # that explained why provenance is impossible. Only executable lines count.
  # Read once into a variable instead of piping into `grep -q`.
  #
  # `producer | grep -q PATTERN` under `set -o pipefail` is a race: -q exits at
  # the first match and closes the pipe, and if the producer is still writing it
  # takes SIGPIPE (141), which pipefail then reports as the pipeline's status --
  # turning a MATCH into a FAIL, nondeterministically.
  #
  # [WITHDRAWN] "It does not bite while the input fits the 64KB pipe buffer (this
  # [WITHDRAWN]  repo's four workflows are ~683 lines, so the producer always
  # [WITHDRAWN]  finishes first)"
  # [WITHDRAWN] "I could not reproduce it in 40 runs across two trees, so the
  # [WITHDRAWN]  flake itself stays UNCONFIRMED"
  #
  # Both are withdrawn as of 2026-08-25. The sibling runbook-citations row had the
  # same shape with a BUILTIN producer, and on clcsolutions/binance-marketdata's
  # real manifest it reported a DIFFERENT set of "nonexistent" series on MOST
  # runs, every one of them declared. Aggregated over five samples that day:
  # 207 of 290 runs, ~71%, no sample below 13/30 and the largest 82/100. The rate
  # tracks machine load; it is not "sometimes".
  #
  # THE 64KB FIGURE WAS NOT A SAFETY MARGIN. Threshold is not a function of input
  # size alone: it depends on the producer (a shell builtin in a forked subshell
  # races from the first element; an external command may buffer first), on how
  # many stages sit between producer and reader (an intervening `sed` absorbs a
  # sub-64KB stream and hides the race entirely), on where the match falls, and on
  # load. A first pass measured a two-stage external producer clean at 9KB and
  # racy at 72KB and concluded the boundary was the 64KB pipe buffer; a second
  # measured the same shape racy at 21-35KB. NEITHER READING WAS WRONG -- the
  # first pass simply never sampled 21-45KB. The data lie on one monotone curve;
  # only the conclusion drawn from the gap was wrong.
  #
  # Match position is the one absolute here, and it was measured rather than
  # assumed: a match on the LAST line never races (0/300 at 182KB, where a
  # first-line match gives 300/300), because grep reads to EOF and the producer
  # finishes.
  #
  # That is the whole lesson. Deciding per row whether THIS instance is safe is
  # the reasoning that produced "UNCONFIRMED" the first time, and it was wrong.
  # So the rule is unconditional and not a judgement call: read the producer into
  # a variable, or use a here-string. Never pipe a producer into `grep -q`. That
  # rule is now enforced mechanically by the `probe-self:no-pipe-into-grep-q` row
  # below, not just asserted here.
  wf_exec="$(grep -rhE "^[^#]*" $wf/*.yaml 2>/dev/null | sed 's/#.*//' || true)"
  # SIGNING IS NOT PROVENANCE, and this row used to accept either. Its pattern
  # was `cosign|--provenance=|actions/attest|attestations:`, so the bare word
  # `cosign` anywhere in any workflow passed a row named artifact-PROVENANCE --
  # and a pipeline that only signs passed it. Measured 2026-08-28 two ways: by
  # slsa-provenance-demo, which ran it over two workflows differing in exactly
  # that property and got the identical verdict, and again here on a fixture
  # whose only step is `cosign sign`. A signature says a key vouched for these
  # bytes; provenance says which source, which builder, which parameters
  # produced them, and that is the claim this row's name makes.
  #
  # `cosign sign` alone no longer matches. `cosign attest` does, as do the
  # attestation-producing forms of the other two.
  #
  # PERMISSION IS NOT PROVENANCE -- the same correction as the paragraph above,
  # one step further, and it was live in this row until 2026-09-21. The
  # accepting pattern used to include `^[[:space:]]*attestations:[[:space:]]*
  # (write|true)`, which is a PERMISSIONS GRANT in a job's `permissions:` block:
  # it confers the capability to attest and produces nothing. Measured on
  # falcon-xyz-udf-service, where this row reported PASS while the attest job
  # was commented out in its entirety: the surviving match was a single
  # `attestations: write` line in a DIFFERENT job (docker-build's permissions
  # block, ci.yaml:92). The row reported provenance from a grant held by a job
  # that never attests.
  #
  # Worth stating because the obvious diagnosis is wrong: the comment stripping
  # works. `sed 's/#.*//'` does remove the commented-out block, and the match
  # did not come from inside a comment -- it came from live YAML that grants a
  # permission. A detector that accepts a capability as evidence of the act is
  # the shape-without-the-property defect this file exists to refuse, and it is
  # exactly what "signing is not provenance" already said about a different
  # token.
  # THE WAIVER IS CHECKED SECOND, not last, and that ordering is a fix rather
  # than a style choice. It used to sit below the `cosign sign` branch, which
  # made the waiver UNREACHABLE IN THE ONE CASE IT IS NAMED FOR: a repo that
  # signs but does not attest hit the FAIL above and never reached
  # `waived artifact-provenance-signing` -- a waiver that is dead code in its
  # own use case, which is the same "a gate nobody can satisfy honestly" shape
  # this file refuses elsewhere. A granted waiver is a human exemption from the
  # obligation, so it outranks every diagnostic FAIL below it; only real
  # provenance (PASS) outranks it.
  if grep -qE "cosign[[:space:]]+attest|--provenance=true|actions/attest(-build-provenance)?@" <<<"$wf_exec"; then
    row "artifact-provenance" PASS "an attestation-PRODUCING step is present (signing alone does not satisfy this row)"
  elif waived artifact-provenance-signing; then
    row "artifact-provenance" NA "live waiver with owner+expiry in registries/waivers.yaml"
  elif grep -qE "^[[:space:]]*attestations:[[:space:]]*(write|true)" <<<"$wf_exec"; then
    row "artifact-provenance" FAIL "a job GRANTS attestations: write but no step produces an attestation -- the permission confers the capability, not the act (cosign attest / --provenance=true / actions/attest-build-provenance). A commented-out attest job leaves exactly this residue"
  elif grep -qE "cosign[[:space:]]+sign" <<<"$wf_exec"; then
    row "artifact-provenance" FAIL "the workflows SIGN but produce no provenance -- a signature attests custody of a key, not where the bytes came from (cosign attest / --provenance=true / actions/attest-build-provenance)"
  else row "artifact-provenance" FAIL "no provenance and no live waiver (an expired or missing waiver is not an exemption)"; fi
fi

# --- 15. CI lanes ---------------------------------------------------------
# A TARGET THAT EXISTS IS NOT A GATE THAT RUNS. These three rows used to check
# that a name appeared in the Makefile and that a file existed, and measured
# 2026-08-28 on a fixture all three PASSED over: a `check-fast:` with an EMPTY
# recipe, a `test-advisory:` with an empty recipe, and a ZERO-BYTE nightly.yaml.
# cheap-gate is the worst of the three, because every other row's meaning
# assumes the cheap gate ran something. The recipe is now read the way make
# reads it -- from the target line to the first line that is neither blank nor
# tab-indented -- which is the same extraction the wiring rows use, and for the
# same reason: a whole-file grep still matches after the recipe is emptied.
recipe_of() { awk -v t="^$1:" '$0 ~ t {f=1;next} f && /^[^	]/ && NF {f=0} f' Makefile 2>/dev/null; }
for pair in "check-fast:cheap-gate" "test-advisory:advisory-lane"; do
  _t="${pair%%:*}"; _row="${pair##*:}"
  if ! grep -q "^${_t}:" Makefile 2>/dev/null; then
    row "$_row" FAIL "no ${_t} target"
  elif [[ -z "$(recipe_of "$_t" | grep -vE '^[[:space:]]*(@?echo|#)' | tr -d '[:space:]')" ]]; then
    row "$_row" FAIL "make ${_t} exists and its recipe runs NOTHING (only echoes or blank) -- a target is not a gate"
  else
    row "$_row" PASS "make ${_t} exists and its own recipe invokes $(recipe_of "$_t" | grep -cvE '^[[:space:]]*(@?echo|#)|^[[:space:]]*$') command(s)"
  fi
done
# A nightly workflow file that exists proves a filename. tier-policy's own note
# says an invalid workflow yields ZERO checks rather than a red one, so an empty
# or job-less file is the fail-open shape this row exists to refuse.
_nightly="$(ls $wf/nightly* 2>/dev/null | head -1)"
if [[ -z "$_nightly" ]]; then
  row "nightly-trends" FAIL "no scheduled trend lane"
elif [[ ! -s "$_nightly" ]]; then
  row "nightly-trends" FAIL "$_nightly exists and is EMPTY -- a zero-byte workflow schedules nothing"
elif ! grep -qE "^[[:space:]]*(schedule|cron):" "$_nightly" || ! grep -qE "^[[:space:]]*jobs:" "$_nightly"; then
  row "nightly-trends" FAIL "$_nightly has no schedule trigger or no jobs: -- it is a file, not a lane"
else
  row "nightly-trends" PASS "scheduled trend lane with jobs in $(basename "$_nightly")"
fi

# --- 16. ops artifacts (present AND their citations resolve) --------------
# PRESENT IS NOT WRITTEN. These four were `[[ -f $f ]] && row ... PASS "present"`
# -- pure existence -- so a repo satisfied the runbook, SLO, alerting and
# ownership dimensions with FOUR EMPTY FILES. Measured 2026-08-29 on an
# instantiated template: truncating RUNBOOK.md, SLO.md and CODEOWNERS to 0 bytes
# left every one of them reading `PASS  present`.
#
# It matters more here than elsewhere, because these are the artifacts a human
# reaches for during an incident. An empty runbook is not the same as a missing
# one: it LOOKS answered, so nobody writes the real thing, and the gap surfaces
# at 3am. A comment-only CODEOWNERS is the same shape -- it assigns no owners
# while appearing to.
#
# The bar is "at least one line that is neither blank nor a comment". Content
# QUALITY is deliberately not judged: runbook-citations-resolve and the alert
# rows already do that, and a keyword list here would be a second, worse copy of
# them -- the two-lists defect this file has been bitten by repeatedly.
# `#` IS A COMMENT IN CODEOWNERS AND A HEADING IN MARKDOWN, so the content test
# cannot be the same for both. The first version of this fix applied the shell
# comment rule to `.md` too, which would have failed a runbook written mostly as
# headings -- legitimate content judged as silence. Caught reviewing this very
# change, before it left the branch.
#
#   CODEOWNERS : a line that is neither blank nor `#`. A comment-only file
#                assigns no owners while looking like it does.
#   *.md       : any non-blank line. Headings ARE content; the failure this row
#                is for is the EMPTY file, not the terse one.
for f in docs/RUNBOOK.md docs/SLO.md observability/alerts.md CODEOWNERS; do
  _ops_name="ops:$(basename "$f")"
  case "$f" in
    *.md) _content_re='^[[:space:]]*[^[:space:]]' ;;
    *)    _content_re='^[[:space:]]*[^[:space:]#]' ;;
  esac
  if [[ ! -f $f ]]; then
    row "$_ops_name" FAIL "missing"
  elif [[ ! -s $f ]]; then
    row "$_ops_name" FAIL "present but EMPTY (0 bytes) -- an empty $f is not a missing one, it is a file that looks answered and is not"
  elif ! grep -qE "$_content_re" "$f" 2>/dev/null; then
    row "$_ops_name" FAIL "present but carries no content line -- nothing in it is stated (for CODEOWNERS: only comments, which assigns no owners)"
  else
    row "$_ops_name" PASS "present, $(grep -cE "$_content_re" "$f" 2>/dev/null) content line(s)"
  fi
done

# --- authz invariants ---------------------------------------------------------
#
# tier-policy: `authz_invariants: required_if_multi_tenant`. Demo:
# least-privilege-rbac-demo.
#
# MULTI-TENANCY IS THE CONDITION, and it is detected from the domain rather than
# asserted: a repo whose types and identifiers carry no tenant/account/org/
# customer scope has no cross-tenant boundary to violate, so demanding an
# invariant about one would red a correct single-tenant service.
#
# The decline path exists for the case the scaffold is in: tenancy words may
# appear in prose while the example flow has no tenants at all. A ratified
# decline is a stated answer; silence would leave the dimension unscored.
#
# code_lines_only: "per-tenant" inside a comment describes a concern, it does
# not create a boundary. Four rows were fixed for that confusion on 2026-08-29.
if declined "authz_invariants"; then
  row "authz-invariants" NA "ratified decline in $SPEC"
else
  _tenant=$(grep -rnEi '\b(tenant|tenantid|accountid|orgid|customerid)\b' \
              --include='*.go' --exclude='*_test.go' internal/ cmd/ pkg/ 2>/dev/null \
            | code_lines_only | wc -l | tr -d ' ')
  if (( _tenant == 0 )); then
    row "authz-invariants" NA "no tenant scope anywhere in non-test code (no tenant/account/org/customer identifier), so there is no cross-tenant boundary an invariant could protect"
  else
    implemented_row "authz-invariants" authz_invariants \
      "with ${_tenant} tenant-scoped site(s) in the code, the test must prove the INVARIANT -- that a principal of tenant A cannot read or mutate tenant B -- not merely that a role check exists somewhere"
  fi
fi

# --- overload: shedding and retry budget --------------------------------------
#
# tier-policy: `overload.ingress_shedding: declared_and_tested` -- with the
# policy's own sharpening beside it, "with the CRITERION that decides what is
# shed and what survives; 'it sheds under load' names no victim and tests
# nothing" -- and `retry_budget: required_where_retries`, a GLOBAL amplification
# cap, never the per-call policy.
#
# BOTH HALVES ARE CONDITIONAL ON THE SERVICE ACTUALLY HAVING THE HAZARD, and
# saying so is the difference between a gate and a tax. A service whose only
# ingress is a read-only health endpoint has no work to shed; a service that
# never retries cannot amplify. Scoring those as failures would red a correct
# repo for a risk it does not carry, which is how a gate earns a reputation
# people route around.
#
# code_lines_only throughout: a comment about backoff is not a retry, and four
# rows were fixed on 2026-08-29 for exactly that confusion.
_ov_ingress=$(grep -rnE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} 'MethodPost|MethodPut|MethodPatch|MethodDelete|\.(Post|Put|Patch|Delete)\(' \
                --include='*.go' --exclude='*_test.go' . 2>/dev/null | code_lines_only | wc -l | tr -d ' ')
if (( _ov_ingress == 0 )); then
  row "overload:ingress_shedding" NA "no ingress accepts work (nothing outside tests registers a mutating HTTP method), so there is nothing to shed and no victim to name"
elif declined "ingress_shedding"; then
  row "overload:ingress_shedding" NA "ratified decline in $SPEC"
else
  implemented_row "overload:ingress_shedding" ingress_shedding \
    "the test must name the CRITERION that decides what is shed and what survives -- 'it sheds under load' names no victim and tests nothing"
fi

# NO TRAILING WORD BOUNDARY, deliberately. `\bretry\b` is the natural regex and
# the wrong one for Go: retries live inside identifiers -- retryOnce,
# maxRetries, withBackoff, retrying -- and the strict form matched none of them.
# Measured with a fixture calling `retryOnce()`: the row read NA "nothing
# retries" with the retry three lines above it. A pattern that cannot see the
# language it reads reports absence for everything.
_ov_retry=$(grep -rniE '\b(retry|retries|backoff)' --include='*.go' --exclude='*_test.go' internal/ cmd/ pkg/ 2>/dev/null \
              | code_lines_only | wc -l | tr -d ' ')
if (( _ov_retry == 0 )); then
  row "overload:retry_budget" NA "nothing outside tests retries, so there is no amplification to cap (required_where_retries)"
elif declined "retry_budget"; then
  row "overload:retry_budget" NA "ratified decline in $SPEC"
else
  implemented_row "overload:retry_budget" retry_budget \
    "the budget must be a GLOBAL amplification cap, not the per-call policy: N clients each retrying 3 times politely is still 3x offered load at the dependency that is already failing"
fi

# --- consistency verification -------------------------------------------------
#
# tier-policy: `consistency_verification.mode:
# required_if_declared_consistency_model`, plus `history_checked: required`
# ("against a recorded history, not against the store's own reporting") and
# `under_induced_fault: required`.
#
# THE CONDITION COULD NEVER BE TRUE. `consistency_model` appears exactly once in
# the whole repo -- inside that policy condition -- and is defined by no format
# doc and shipped by no template. Meanwhile production.yaml DOES declare the
# model, under `semantics.consistency`. Two names for one fact, so nothing
# connected them, so the dimension was unreachable by construction: a
# `required_if_declared_X` where X has no declaration format is permanently NA
# and reads like a dimension that simply never applies. Found 2026-08-29 by
# trying to score it.
#
# This reads the field that EXISTS. The policy's condition keeps its name; the
# probe stops waiting for a key nobody can write.
_cons=$(awk '/^[[:space:]]*semantics:/{f=1;next} f && /^[[:space:]]*consistency:/{sub(/^[^:]*:[[:space:]]*/,"");print;exit} f && /^[[:space:]]{0,4}[a-z_]+:/{f=0}' "$SPEC" 2>/dev/null | head -1)
if [[ -z "$_cons" ]] || placeholder_value "$_cons"; then
  row "consistency-verification" NA "no consistency model declared under semantics.consistency in $SPEC -- nothing to verify a history against"
else
  implemented_row "consistency-verification" consistency_verification \
    "the test must check a RECORDED HISTORY (not the store's own reporting) under an INDUCED fault -- partition, failover or clock skew. A single-writer service with no concurrent-writer conflict resolution has no anomaly to find and should carry a ratified decline saying so, which is a stated answer rather than an unscored dimension"
fi

# --- 16a. SLO objectives: defined AND human-ratified -------------------------
#
# tier-policy: `slo.objective: human_ratified`, `slo.sli.defined:
# required_per_user_facing_capability`. Fifth key off policy-coverage's
# known-unscored work list; its demo is error-budget-freeze-demo.
#
# ops:SLO.md above answers "is there a file with content". This answers the
# question that file exists to settle: has a human AGREED to a number? An SLO
# nobody ratified is a wish -- and the template says so about itself, in its own
# first line, which is why the vocabulary below is the template's own:
# `**Proposed objective:**` for a number awaiting agreement, `**Objective:**`
# for one that has it.
#
# THE SCAFFOLD FAILS THIS UNTIL A HUMAN RATIFIES, and that is deliberate, the
# same shape as load-baseline: the artifact cannot be minted by the framework
# because the number is not the framework's to choose. prod-new Phase 3 gained
# the ratification step in the same commit that added this row -- a red with no
# documented path to green is the defect this repo keeps fixing, so the row and
# the step ship together.
#
# NOT CHECKED HERE: `error_budget: computed` ("a balance, not a prose target")
# and `window: declared`. Both need the objective to exist first; scoring them
# before anything is ratified would red a repo for arithmetic on a number nobody
# has agreed to yet.
_slo_f="docs/SLO.md"
if [[ ! -f "$_slo_f" ]]; then
  row "slo-objectives-ratified" FAIL "$_slo_f is missing -- ops:SLO.md reports the file, this row reports whether anyone agreed to what is in it"
else
  _sli_n=$(grep -cE '^##+[[:space:]]*SLI[:[:space:]]' "$_slo_f" 2>/dev/null || true)
  _obj_ratified=$(grep -cE '^[[:space:]]*[-*]?[[:space:]]*\*\*Objective:' "$_slo_f" 2>/dev/null || true)
  _obj_proposed=$(grep -cE '^[[:space:]]*[-*]?[[:space:]]*\*\*Proposed objective:' "$_slo_f" 2>/dev/null || true)
  if (( _sli_n == 0 )); then
    row "slo-objectives-ratified" FAIL "$_slo_f declares no SLI (no '## SLI:' section) -- a document with no service level indicator states no service level"
  elif (( _obj_ratified == 0 )); then
    row "slo-objectives-ratified" FAIL "${_sli_n} SLI(s) defined but ZERO objectives ratified (${_obj_proposed} still marked 'Proposed objective') -- an objective nobody agreed to is a wish, and the error budget computed from it is arithmetic on a guess. prod-new Phase 3 step 4b is where this gets ratified"
  elif (( _obj_ratified < _sli_n )); then
    row "slo-objectives-ratified" PASS "${_obj_ratified}/${_sli_n} SLI(s) carry a ratified objective (+${_obj_proposed} still proposed and awaiting human ratification)"
  else
    row "slo-objectives-ratified" PASS "${_obj_ratified}/${_sli_n} SLI(s) carry a ratified objective"
  fi
fi

# --- 16b. deployment resource limits ----------------------------------------
#
# tier-policy: `deployment_resource_limits: required_if_deployment_artifacts`.
# One of the keys policy-coverage.sh has carried on its known-unscored work list
# with the demo that proves the mechanism (noisy-neighbor-demo). The demo showed
# it; this scores it.
#
# A container with no limits is not a container with generous limits: under
# contention it takes whatever the node has, and the pod that gets OOM-killed is
# whichever one asked politely. That is the whole noisy-neighbour failure, and
# it is decidable statically from the manifests.
#
# REQUIRED_IF, so absence of deployment artifacts is NA and not a pass. A repo
# that deploys nothing has nothing to limit -- checked-and-none. A repo WITH
# manifests that omit limits has been measured and found wanting.
#
# WHAT THIS CANNOT PROVE, stated rather than implied:
#   * limits injected at deploy time -- a Kustomize overlay, a Helm value, an
#     admission webhook, a LimitRange in the namespace. This reads the manifests
#     in the repo; a repo whose base has no limits and whose overlay adds them
#     will FAIL here and be correct in production. That is a false red and the
#     honest answer to it is a ratified decline naming the overlay, not a
#     weaker check -- the alternative (accept any repo that mentions limits
#     anywhere) passes the repo that mentions them in a comment.
#   * whether the limit is the RIGHT size. A 1m CPU limit satisfies this row and
#     throttles the service to a stop. Sizing is what the load baseline and the
#     saturation point are for.
# Both cpu AND memory are required because one alone is the common half-measure:
# memory-only still lets a busy loop starve its neighbours, cpu-only still lets
# a leak take the node down.
_dep_files=$(grep -rlE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} '^[[:space:]]*kind:[[:space:]]*(Deployment|StatefulSet|DaemonSet|CronJob|Pod)[[:space:]]*$' \
               --include='*.yaml' --include='*.yml' . 2>/dev/null \
             | grep -vE '/(\.git|node_modules|vendor)/' | sort -u)
_compose=$(find . -maxdepth 3 \( -name 'docker-compose*.yml' -o -name 'docker-compose*.yaml' -o -name 'compose.y*ml' \) \
             ${PROBE_FIND_EXCLUDES[@]+"${PROBE_FIND_EXCLUDES[@]}"} 2>/dev/null | sort -u)

if [[ -z "$_dep_files" && -z "$_compose" ]]; then
  row "deployment-resource-limits" NA "no deployment artifacts in this repo (no k8s workload manifest, no compose file), so there is nothing to set limits on -- checked and none, not unchecked"
elif ! command -v python3 >/dev/null 2>&1; then
  row "deployment-resource-limits" FAIL "python3 is unavailable, so the manifests could not be parsed -- unparsed is not compliant"
elif ! py_yaml_ok; then
  row "deployment-resource-limits" FAIL "$PYYAML_MISSING_MSG"
else
  _dl_out=$(printf '%s\n%s\n' "$_dep_files" "$_compose" | grep -v '^$' | python3 -c '
import sys, yaml

problems, checked = [], 0

def want(c, path, kind):
    """A container needs BOTH cpu and memory limits. One of the two is the
    common half-measure: memory-only still lets a busy loop starve its
    neighbours, cpu-only still lets a leak take the node down."""
    global checked
    checked += 1
    name = c.get("name") or "<unnamed>"
    res = (c.get("resources") or {}) if isinstance(c, dict) else {}
    lim = (res.get("limits") or {}) if isinstance(res, dict) else {}
    missing = [k for k in ("cpu", "memory") if not lim.get(k)]
    if missing:
        problems.append("%s: %s %s has no %s limit" % (path, kind, name, "/".join(missing)))

for path in (l.strip() for l in sys.stdin if l.strip()):
    try:
        docs = list(yaml.safe_load_all(open(path).read()))
    except Exception as e:
        problems.append("%s: unparseable (%s)" % (path, str(e).replace("\n", " ")[:80]))
        continue
    for d in docs:
        if not isinstance(d, dict):
            continue
        # kubernetes workload
        if d.get("kind") in ("Deployment", "StatefulSet", "DaemonSet", "CronJob", "Pod"):
            spec = d.get("spec") or {}
            # walk down to the pod template wherever it sits
            for _ in range(4):
                if isinstance(spec, dict) and "template" in spec:
                    spec = (spec.get("template") or {}).get("spec") or {}
                elif isinstance(spec, dict) and "jobTemplate" in spec:
                    spec = (spec.get("jobTemplate") or {}).get("spec") or {}
                else:
                    break
            for key in ("containers", "initContainers"):
                for c in (spec.get(key) or []) if isinstance(spec, dict) else []:
                    if isinstance(c, dict):
                        want(c, path, d.get("kind"))
        # docker compose
        elif "services" in d and isinstance(d.get("services"), dict):
            for sname, s in d["services"].items():
                if not isinstance(s, dict):
                    continue
                checked += 1
                dep = (s.get("deploy") or {}).get("resources", {}) if isinstance(s.get("deploy"), dict) else {}
                lim = dep.get("limits") or {}
                has_mem = bool(s.get("mem_limit") or lim.get("memory"))
                has_cpu = bool(s.get("cpus") or lim.get("cpus"))
                miss = [n for n, ok in (("cpu", has_cpu), ("memory", has_mem)) if not ok]
                if miss:
                    problems.append("%s: service %s has no %s limit" % (path, sname, "/".join(miss)))

if checked == 0:
    print("ZERO|deployment manifests were found but contained no container or service definition")
elif problems:
    print("FAIL|%d of %d container(s)/service(s) declare no resource limit: %s" %
          (len(problems), checked, "; ".join(problems[:3])))
else:
    print("PASS|%d container(s)/service(s) across the deployment manifests declare both cpu and memory limits" % checked)
' 2>&1)
  case "${_dl_out%%|*}" in
    PASS) row "deployment-resource-limits" PASS "${_dl_out#*|}" ;;
    ZERO) row "deployment-resource-limits" FAIL "${_dl_out#*|} -- a manifest the parser could not find containers in is not a manifest that passed" ;;
    FAIL) row "deployment-resource-limits" FAIL "${_dl_out#*|}. An unlimited container does not get generous limits, it gets whatever the node has under contention" ;;
    *)    row "deployment-resource-limits" FAIL "the limits parser produced no verdict: $(printf '%s' "$_dl_out" | head -1 | cut -c1-160)" ;;
  esac
fi

if [[ -f docs/RUNBOOK.md && -f observability/emitted-metrics.yaml ]]; then
  # Derive the series-name pattern from the MANIFEST, never from one org's
  # hardcoded prefix.
  #
  # This row used to grep for `clc[a-z]*_[a-z0-9_]+`. For any repo whose
  # series are not clc-prefixed that matched nothing, counted zero failures,
  # and reported "every cited series exists" having checked NOTHING -- a
  # green row that had verified precisely zero citations. The template's own
  # metrics are svc_*, so the standard shipped this row passing vacuously
  # against ITSELF, which is the exact defect class the whole framework
  # exists to catch.
  #
  # Second defect in the same two lines: the membership test was
  # `grep -q "$m" <manifest>`, a SUBSTRING search. A truncated or misspelled
  # citation like `svc_units_conserved` matched the manifest line for
  # `svc_units_conserved_violations_total` and resolved happily. The test is
  # now an exact match against the declared names.
  declared_series=(); while IFS= read -r _l || [[ -n "$_l" ]]; do declared_series+=("$_l"); done < <(grep -oE '^[[:space:]]*-[[:space:]]*name:[[:space:]]*[a-zA-Z_][a-zA-Z0-9_]*' observability/emitted-metrics.yaml | awk '{print $NF}' | sort -u)
  # The prefixes actually in use (token up to and including the first "_").
  series_prefixes=(); while IFS= read -r _l || [[ -n "$_l" ]]; do series_prefixes+=("$_l"); done < <(printf '%s\n' ${declared_series[@]+"${declared_series[@]}"} | sed -E 's/^([a-zA-Z]+_).*/\1/' | sort -u)
  cited=0; bad=0; missing=""
  if ((${#series_prefixes[@]})); then
    _pat="$(printf '%s|' ${series_prefixes[@]+"${series_prefixes[@]}"})"; _pat="(${_pat%|})"
    # A `declared_blob=$(printf '%s\n' "${declared_series[@]}")` used to sit
    # here, under a comment explaining that it was built once and deliberately
    # not piped into `grep -q`. BOTH ARE GONE, and the reason is worth keeping,
    # because the variable outlived its reader by a whole merge.
    #
    # Two branches fixed the SAME SIGPIPE race in THIS row by different means:
    # fix/probe-defects-and-shared-selftest introduced this blob plus a
    # `grep -qx "$m" <<<"$declared_blob"` membership test, and
    # fix/probe-sigpipe-pipefail-membership replaced the test with the
    # subprocess-free array join now at the `[[ " ${declared_series[*]-} " ... ]]`
    # line below. The reconciliation merge kept the array join -- the stronger
    # fix -- but kept this branch's ASSIGNMENT too, because the two edits touched
    # different lines and git had no conflict to raise. The result compiled, cost
    # a subshell per invocation, and was read by nothing.
    #
    # That is the same defect class as the duplicated `grep_x` this merge also
    # had to repair: a clean three-way merge silently composing two halves of two
    # different fixes. The dangerous part was never the wasted subshell -- it was
    # this comment, which sat in the file's longest SIGPIPE explanation asserting
    # that the safe-membership mechanism lived HERE. Anyone repairing this row
    # would have read it as load-bearing and reasoned from it. A comment that
    # describes a variable nothing consumes is worse than no comment: it is a
    # false map of the gate.
    #
    # The live membership test, and the full argument for it, are on the
    # `[[ " ${declared_series[*]-} " == *" $m "* ]]` line further down.
    while read -r m; do
      [[ -n "$m" ]] || continue
      # A Prometheus series name never ENDS in an underscore. A token that does
      # is the prefix half of an alternation the runbook wrote for a human --
      # `grep -E 'clcbinance_ws_(connects_total|reconnects_total)'` -- and the
      # extractor stops at the `(`, inventing a series that was never cited.
      # Measured in clcsolutions/binance-marketdata: two such "missing" series,
      # `clcbinance_ws_` and `clcmd_venue_`, both from legitimate runbook
      # commands. A gate that invents a citation and then reports it unresolved
      # sends someone to fix a document that was correct.
      [[ "$m" == *_ ]] && continue
      # Not declared: a token DEFINED as a key ("tok": / `tok`:) and NOT metric-shaped is a runbook
      # term (health-check name), not a citation; metric-shaped tokens are always citations.
      [[ " ${declared_series[*]-} " == *" $m "* ]] || runbook_token_is_series_ref "$m" docs/RUNBOOK.md || continue
      cited=$((cited+1))
      # NOT `printf ... | grep -qx "$m"`. Under this file's `set -o pipefail` that
      # pipeline is the SIGPIPE race the artifact-provenance row above describes --
      # and here it is CONFIRMED, because the producer is a BUILTIN in a forked
      # subshell, which races from the very first element instead of buffering first.
      # `grep -q` exits at the first match and closes the pipe, printf takes SIGPIPE
      # (141), pipefail reports the pipeline as failed, and a series that IS declared
      # gets reported missing.
      #
      # Measured on clcsolutions/binance-marketdata 2026-08-25, unchanged tree, real
      # manifest and RUNBOOK. THE RATE IS LOAD-DEPENDENT, so it is given as a spread
      # and not as one number: four samples that day gave 65/100, 24/30, 23/30 and
      # 13/30 pre-fix -- between a third and two thirds of runs. Post-fix: 0/100 and
      # 0/30, every sample. In the 100-run sample, 23 DISTINCT series were reported
      # nonexistent across runs and all 23 are in the manifest (56 declared, 28
      # cited). An earlier draft of this comment said "23 of 30 ... and 15 of 30 in
      # an independent replication"; the 15 was never measured by anyone and is
      # withdrawn. A wrong number in a comment about a gate that reports a different
      # answer every run is the exact failure this row is being repaired for.
      #
      # Isolated, match at the FIRST element: ~1-5/100 at 10 elements, ~5-9/100 at
      # 100, ~38-51/100 at 2000, 100% at 20000, always exit 141. Match at the LAST
      # element: 0/100 -- grep reads to EOF so printf finishes. A small manifest does
      # not make this safe, only rarer.
      #
      # A gate that reports a different finding every run trains people to re-run it
      # until it is green, which is worse than no gate at all.
      #
      # The joined-array membership test has no pipeline, no subprocess and no race.
      # The delimiter is safe STRUCTURALLY, not by convention: `declared_series` is
      # built by `awk '{print $NF}'`, which yields a whitespace-delimited field, so an
      # element cannot contain a space or tab. The surrounding spaces make it an
      # exact-token test rather than the substring search this row's comment above
      # already had to fix once.
      #
      # It is also a LITERAL test where `-x` was a REGEX one, and that is a real
      # semantic difference, not a no-op. Three inputs make the two disagree:
      # `$m` containing `.` or `^` (regex to grep, literal here), and an array element
      # containing a space (impossible per the awk argument above). All three are
      # unreachable with today's extractor -- but note the extractor at the mapfile
      # above is `[a-zA-Z_][a-zA-Z0-9_]*`, which admits UPPERCASE; it is the DATA that
      # is all lowercase, not the code. No uppercase letter is a metacharacter, so the
      # conclusion holds either way. Glob metacharacters in `$m` are already inert
      # because `" $m "` is quoted inside `[[ ]]`; verified with `*` and `?`.
      #
      # `[*]-` and not `[*]`: on bash before 4.4 (including macOS /bin/bash 3.2) an EMPTY
      # array under `set -u` is treated as unbound. The `-` costs nothing and removes the
      # question; `series_prefixes` always has an element here (see above), so this is
      # purely defensive. The arrays are filled by `while read` loops, not `mapfile`,
      # so the file runs unchanged on 3.2.
      #
      # ONE COUPLING THIS TEST HAS AND THE OLD ONE DID NOT: `"${arr[*]}"` joins
      # with the FIRST CHARACTER OF IFS, not with a space. This file assigns IFS
      # ZERO times outside the `IFS= read` prefix form (which is scoped to its
      # own command), so the join is a space and the test is exact. If anyone
      # ever sets a global IFS above this line, this row starts reporting
      # declared series as missing -- the exact failure it was just repaired for.
      # This is CHECKED MECHANICALLY by the `probe-self:no-pipe-into-grep-q` row
      # near the lint section, which fails on a global IFS assignment as well as
      # on a piped `grep -q`. An earlier draft of this comment claimed the check
      # was mechanical when it was a grep someone had run by hand once; review
      # caught that, and the honest repair was to build the check rather than to
      # soften the sentence.
      #
      # INDEPENDENT CONFIRMATION, kept from the parallel fix that a second
      # session wrote for this same line (branch
      # fix/probe-profiling-continuous-and-tracing-global, commit 654e723).
      # It reached the same diagnosis from a different observation and named a
      # DIFFERENT pair of series -- clcbinance_bar_duplicates_total and
      # clcbinance_bar_gap_days_total -- where the run that motivated the
      # reconciliation named clcbinance_bar_duplicates_total and
      # clcmd_upstream_invalid_venue_items_total. That the reported set varies
      # across observers is the strongest evidence the defect is the race and
      # not a real manifest gap. That session's repair was a here-string
      # (`grep -qxF -- "$m" <<<"$(printf ...)"`); measured over 300 runs on the
      # binance tree it is also 0/300, so it was correct. This joined-array form
      # is kept over it because it forks no subshell at all and because the
      # `probe-self:no-pipe-into-grep-q` row can enforce it mechanically. The
      # here-string form is explicitly QUIET under that row (selftest case
      # "here-string into grep -q"), so neither fix would have broken the other.
      [[ " ${declared_series[*]-} " == *" $m "* ]] || { bad=$((bad+1)); missing="${missing} $m"; }
    done < <(grep -ohE "\\b${_pat}[a-z0-9_]+\\b" docs/RUNBOOK.md | sort -u)
  fi
  if (( bad > 0 )); then
    row "runbook-citations-resolve" FAIL "$bad of $cited cited series do not exist:${missing}"
  elif (( cited == 0 )); then
    row "runbook-citations-resolve" FAIL "RUNBOOK cites ZERO of the ${#declared_series[@]} declared series -- nothing was checked, and nothing-checked is not everything-resolves"
  else
    row "runbook-citations-resolve" PASS "$cited/${#declared_series[@]} declared series cited, all resolve"
  fi
fi
for r in flags waivers quarantine contract-debt; do
  [[ -f registries/$r.yaml ]] || { row "registries" FAIL "registries/$r.yaml missing"; break; }
done
[[ -f registries/contract-debt.yaml ]] && row "registries" PASS "4 liability registries present"
if [[ -x scripts/check-registries.sh ]]; then
  if out=$(bash scripts/check-registries.sh 2>&1); then
    row "registries-expiry-gated" PASS "$(grep -oE '[0-9]+ entries checked[^,]*' <<<"$out" | head -1); expiry gates the build"
  else
    # THE EVIDENCE FALLS BACK, because the failure is not always an expiry.
    # This line used to be `FAIL "$(grep -m1 EXPIRED <<<"$out")"`, and when
    # check-registries.sh failed for any OTHER reason the grep matched nothing
    # and the row printed a FAIL with a BLANK evidence column. Measured
    # 2026-08-28 on a freshly instantiated template: the script exits 1 saying
    # `MALFORMED no entries found in registries/`, zero lines contain EXPIRED,
    # and the probe reported a failure it could not describe. A row that
    # detects a problem and then says nothing about it sends its reader to
    # guess, which is the same disservice as not firing at all.
    _why="$(grep -m1 -E 'EXPIRED|MALFORMED|ERROR' <<<"$out")"
    [[ -z "$_why" ]] && _why="$(grep -vE '^[[:space:]]*$' <<<"$out" | tail -1)"
    [[ -z "$_why" ]] && _why="check-registries.sh exited non-zero and produced NO output -- the gate failed silently, which is itself the finding"
    row "registries-expiry-gated" FAIL "$_why"
  fi
else row "registries-expiry-gated" FAIL "registries are recorded but nothing enforces expiry — a stale waiver is a permanent silent exemption"; fi

# --- 17. contract artifacts exist for the work (audit finding: never written) --
ctxdir="${PROD_CONTEXT_DIR:-.prod/context}"
# PRESENT IS NOT POPULATED. This was two `ls` globs, so a pair of ZERO-BYTE
# files named resolved-context.yaml and change-plan.yaml passed it. Measured
# 2026-08-29 by truncating both in an instantiated template: PASS,
# "resolved-context + change-plan present". The row exists because of an audit
# finding that these were NEVER WRITTEN, and its whole point is that there is
# something to audit the diff against -- which an empty file is not.
#
# Checked now: the file exists, is non-empty, and parses as a YAML MAPPING. Not
# checked, deliberately: which keys it carries. The formats live in
# _shared/formats/ and evolve; a key list here would be a second copy that must
# agree with them, and this file has already been bitten twice today by two
# lists that had to agree. Emptiness is the failure this row was written for.
_ca_why=""
_ca_ok=1
for _pat in '*resolved-context*.y*ml' '*change-plan*.y*ml'; do
  # shellcheck disable=SC2086
  _f=$(ls $ctxdir/$_pat 2>/dev/null | head -1)
  if [[ -z "$_f" ]]; then
    _ca_ok=0; _ca_why="${_ca_why} no file matching ${_pat} in $ctxdir;"
    continue
  fi
  if [[ ! -s "$_f" ]]; then
    _ca_ok=0; _ca_why="${_ca_why} ${_f} is EMPTY (0 bytes) -- present but nothing to audit against;"
    continue
  fi
  if command -v python3 >/dev/null 2>&1; then
    if ! py_yaml_ok; then
      _ca_ok=0
      case "$_ca_why" in *"$PYYAML_MISSING_MSG"*) ;; *) _ca_why="${_ca_why} ${PYYAML_MISSING_MSG};" ;; esac
      continue
    fi
    _parse=$(python3 -c '
import sys, yaml
try:
    d = yaml.safe_load(open(sys.argv[1]).read())
except Exception as e:
    print("unparseable: %s" % str(e).replace("\n"," ")[:120]); raise SystemExit(0)
if d is None: print("parses to nothing")
elif not isinstance(d, dict): print("is a %s, not a mapping" % type(d).__name__)
' "$_f" 2>&1)
    [[ -n "$_parse" ]] && { _ca_ok=0; _ca_why="${_ca_why} ${_f} ${_parse};"; }
  fi
done
if (( _ca_ok )); then
  row "contract-artifacts" PASS "resolved-context + change-plan present in $ctxdir, non-empty, and parsing as YAML mappings"
else row "contract-artifacts" FAIL "contract artifacts unusable:${_ca_why} — nothing to audit the diff against"; fi

# --- 18. ratification packages back every ratified invariant -----------------
if ! ls verification/ratified/*_test.go >/dev/null 2>&1 && registry_present; then
  # Registry mode: each distinct registry id is one ratified invariant's evidence
  # trail, and every spec invariant must have one. A count alone would let a
  # surplus id hide a missing one.
  registry_cite
  inv=$(registry_inv_count "$SPEC")
  pkgs=$REG_ID_COUNT
  reg_spec_ids=$(registry_spec_ids "$SPEC")
  reg_unbacked=""
  for _rid in $reg_spec_ids; do
    grep -qxF -- "$_rid" <<<"$REG_IDS" || reg_unbacked+=" $_rid"
  done
  if [[ $(ratification_pkgs_verdict "$pkgs" "$inv" "$reg_unbacked") == PASS ]]; then
    row "ratification-packages" PASS "$pkgs registry invariant id(s) for $inv ratified invariants in $REG_TSV"
  else
    row "ratification-packages" FAIL "$pkgs registry invariant id(s) for $inv ratified invariants; spec id(s) with NO registry row:${reg_unbacked:- (none -- the count is short)}"
  fi
  reg_cv=$(registry_cites_verdict "$REG_ROWS" "$REG_BAD")
  if [[ "${reg_cv%%$'\t'*}" == FAIL ]]; then
    row "ratification-citations" FAIL "${reg_cv#*$'\t'}"
  else
    row "ratification-citations" PASS "$REG_ROWS registry row(s) each cite a test that exists in its package and a patch that exists"
  fi
elif ls verification/ratified/*_test.go >/dev/null 2>&1; then
  # Same class of bug as the fuzz counter above, and it survived that fix
  # because I repaired the instance that bit instead of sweeping the pattern:
  # `grep -c` prints "0" AND exits non-zero on zero matches, so `|| echo 0`
  # appends a SECOND line and every later (( )) throws. This one only fires when
  # the spec exists with an EMPTY invariants list -- a freshly bootstrapped repo,
  # precisely the state this probe is pointed at first.
  inv=$(grep -cE '^[[:space:]]*-[[:space:]]' <(sed -n '/^invariants:/,/^[a-z_]*:/p' "$SPEC" 2>/dev/null) 2>/dev/null | head -1)
  inv=${inv:-0}
  pkgs=$(ls "$RATIFY_QUEUE_DIR"/*.y*ml 2>/dev/null | wc -l | tr -d ' ')
  if (( pkgs > 0 && pkgs >= inv )); then row "ratification-packages" PASS "$pkgs packages for $inv ratified invariants"
  else row "ratification-packages" FAIL "$pkgs ratification packages for $inv ratified invariants — the queue is the evidence trail"; fi

  # Every package's `test.function` must name a test that EXISTS. The probe
  # executes `expect_red`, so a package can carry a `function:` naming a test
  # that was renamed or deleted and stay green forever -- the citation rots
  # into a tombstone and the package still reads as evidence. Found in
  # clcsolutions/marketdata: 004 cited TestFailedFetchNeverReplacesLiveCatalog
  # while the test is TestFailedFetchNeverDestroysLastKnownDrift, and nothing
  # in the gate could tell.
  rp_missing=""
  rp_drift=""
  rp_checked=0
  for rp in "$RATIFY_QUEUE_DIR"/*.y*ml; do
    [[ -f "$rp" ]] || continue
    # ONE parser, the same one the non-vacuity row uses to decide what to
    # execute. This used to be two independent awk expressions and they
    # disagreed in BOTH directions -- measured by a reviewer against the real
    # packages: `expect_red:Foo` (no space after the colon, which YAML allows
    # and the stdlib parser reads fine) made the awk return empty, so the drift
    # check SILENTLY SKIPPED while the row printed PASS claiming it had
    # compared them; and a legally single-quoted `expect_red: 'Foo'` produced a
    # false FAIL, because the awk does not strip quoting and the real parser
    # does. A row that asserts a comparison it did not perform is worse than no
    # row.
    rp_fn=$(cited_function "$rp")
    # rp_red removed 2026-08-30: its value stopped being read when the guard
    # described below was dropped and the comparison moved inside
    # citation_drift, which calls executed_function itself. A dead assignment
    # that still invokes a helper reads like it does something.
    [[ -z "$rp_fn" ]] && continue
    rp_checked=$((rp_checked+1))
    grep -rqE ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} "func[[:space:]]+${rp_fn}\(" --include='*_test.go' . 2>/dev/null \
      || rp_missing+="$(basename "$rp"):$rp_fn "
    # And it must be the SAME test the non_vacuity_check EXECUTES.
    #
    # Checking only that the cited function exists is weaker than what the
    # packages themselves promise: their comment says the declarative citation
    # is taken from expect_red "so the two cannot drift into naming different
    # tests". Existence alone permits exactly that drift -- cite test A, execute
    # test B, both real, gate green, and the package's evidence describes
    # something the probe never ran. A gate weaker than the comment it enforces
    # leaves the comment doing the work.
    # No `-n "$rp_red"` guard any more: an EMPTY expect_red used to make the
    # comparison skip silently, which is exactly the fail-open above. A package
    # that cites a function and executes nothing is drift too.
    drift=$(citation_drift "$rp")
    [[ -n "$drift" ]] && rp_drift+="$drift "
  done
  if (( rp_checked == 0 )); then
    row "ratification-citations" FAIL "no ratification package declares a test.function — the citation is what makes the package evidence"
  elif [[ -n "$rp_missing" ]]; then
    row "ratification-citations" FAIL "cited test(s) do not exist: $rp_missing"
  elif [[ -n "$rp_drift" ]]; then
    row "ratification-citations" FAIL "cited test != executed test: $rp_drift -- the package names one test as its evidence and the non-vacuity check runs another"
  else
    row "ratification-citations" PASS "$rp_checked cited test function(s) resolve AND match the test each non_vacuity_check executes"
  fi
fi

# --- 19. candidate tests are segregated OUT of the blocking lane -------------
# Matched as a PROVENANCE HEADER (`// provenance: candidate` at the start of a
# comment line), not as the bare string anywhere in the file. The loose form
# counted a file that merely MENTIONS the convention in prose -- it fired on a
# comment reading "only `provenance: candidate` files carry a ttl", declaring a
# blocking-lane file an untagged candidate. Same shape as a citation being
# indistinguishable from a tombstone: a checker that reads prose cannot tell a
# declaration from a discussion of one.
# The header may carry a suffix that starts with `(` or `,` (`candidate (TTL: 90d)`,
# `candidate, ttl 2027-04-01`, `candidate; ttl: ..`, `candidate -- reason`) or end the
# line; a prose word after it (`candidate files carry a ttl`) does not count. The old form
# accepted only `(`/`,`, so `candidate; ttl:` and `candidate -- reason` -- the shapes real
# repos ship -- matched 0 files and the row reported NA over a tree full of candidates.
# The tag is `//go:build` (any expression term, not negated) or the pre-1.17 `// +build`.
# Tagging is checked PER FILE: comparing the count of tagged files with the count of
# candidate files compared two unrelated sets (one untagged candidate plus two tagged
# files elsewhere passed).
cand_hdr='^[[:space:]]*//[[:space:]]*provenance:[[:space:]]*candidate([[:space:]]*$|[[:space:]]*[(,;:.]|[[:space:]]*(--|-|—))'
cand_tag='^//go:build (.*[^[:alnum:]_!])?candidate([^[:alnum:]_]|$)|^// \+build (.*[ ,])?candidate([ ,]|$)'
cand_files=$(grep -rlE "$cand_hdr" --include='*_test.go' ${PROBE_GREP_EXCLUDES[@]+"${PROBE_GREP_EXCLUDES[@]}"} . 2>/dev/null | sort)
cand=0; cand_bad=0; cand_bad_list=""
while IFS= read -r cf; do
  [[ -n "$cf" ]] || continue
  cand=$((cand+1))
  if ! grep -qE "$cand_tag" "$cf" 2>/dev/null; then
    cand_bad=$((cand_bad+1))
    (( cand_bad <= 5 )) && cand_bad_list+="${cand_bad_list:+, }$cf"
  fi
done <<<"$cand_files"
if (( cand == 0 )); then row "candidate-lane-segregated" NA "no candidate tests"
elif (( cand_bad == 0 )); then row "candidate-lane-segregated" PASS "$cand candidate files, all build-tagged"
else row "candidate-lane-segregated" FAIL "$cand_bad of $cand candidate files run in the BLOCKING lane: $cand_bad_list"; fi

# --- 20. provenance headers on every ADDED test func ------------------------
# Only functions the diff ADDS are in scope: pre-existing tests in a touched
# file predate the convention and are not this change's debt.
# THE OUTER `if` HAD NO `else`, so a checkout where the base ref cannot be
# resolved emitted NO ROW AT ALL. The not-probed meta-guard then turned that
# into a counted FAIL whose message says the row "counts in neither PASS, FAIL
# nor NA" -- a dimension reported as unmeasurable by a guard, rather than by
# the dimension itself, which is the least actionable form the report can take.
# Reported by fd1az on okx-marketdata#8.
#
# Two halves. First, stop failing to resolve a base that usually exists: a CI
# checkout may have `main` without `origin/main`, or the default branch may not
# be called main at all, so try the remote HEAD the repo actually declares
# before giving up. Second, when none of them resolve, SAY SO in a row of this
# dimension's own -- and say it as FAIL, because "I could not measure whether
# added tests carry provenance headers" is not a ratified decline.
#
# THE LIST BELOW WAS HALF THE COMMENT ABOVE, until 2026-08-29. It read
# `origin/main main <origin/HEAD>`: the remote HEAD the repo actually declares
# was tried LAST rather than "before giving up", and `master` did not appear at
# all -- so a repo whose default branch is master, with no local origin/HEAD
# ref, resolved no base and this dimension reported FAIL/UNMEASURED while being
# structured perfectly correctly.
#
# That is not a hypothetical. mselser95/production-skills, the repo that SHIPS
# this probe, is on `master`. Measured 2026-08-29 by instantiating the template
# into a sandbox on `master` with no remote: `no diff base resolves (tried
# origin/main, main, origin/HEAD)`. Fail-closed and therefore not dangerous,
# but an assertion that fires when nothing is wrong is the failure mode this
# file has recorded four times -- it trains people to widen it until it is gone.
#
# Order is now: what the remote DECLARES first (authoritative, and it settles a
# repo that carries both a stale `main` and a real `master`), then the literal
# fallbacks for a checkout with no origin/HEAD ref.
#
# `develop` JOINED THE LIST 2026-09-14, and the measurement that put it there
# is worth keeping. bloXroute-Labs/falcon-xyz-api-service defaults to `develop`
# -- the org's convention, with no `main` or `master` at all. It passed this row
# locally and FAILED it in CI on the same commit, because the only thing that
# resolved locally was `refs/remotes/origin/HEAD`, and actions/checkout does not
# create that ref. So the authoritative path silently does not exist in CI, and
# every fallback was a branch name the repo does not have.
#
# develop goes LAST deliberately. A repo whose default is main but which also
# carries a stale `develop` must still resolve main, so the specific names keep
# their precedence and this only catches the case where nothing else exists.
#
# This is widening the INPUTS the row accepts, not the ANSWER it demands: when
# no base resolves it still FAILs, and it still refuses to call an unmeasured
# dimension a met one.
prov_base=""
for _ref in "$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)" \
            origin/main origin/master main master origin/develop develop; do
  [ -n "$_ref" ] || continue
  if prov_base=$(git merge-base HEAD "$_ref" 2>/dev/null) && [ -n "$prov_base" ]; then break; fi
  prov_base=""
done
if base="$prov_base"; [ -n "$base" ]; then
  # Benchmarks are excluded: they are neither blocking nor candidate — they
  # live in their own non-gating lane, so a provenance header would claim a
  # lane membership they do not have.
  # PAIRED, NOT COUNTED. Counting added `provenance:` lines against added funcs
  # turned a pure rename red (the header line is unchanged, so the diff has a
  # `+func` and no `+provenance:`), and passed a diff where one func had two
  # headers and its neighbour none. Each added func is looked up in the HEAD
  # post-image and must have a `// provenance:` line in the comment block right
  # above its declaration (<= 12 lines: `verifies:`/`author:`/blank `//` allowed).
  prov_funcs=$(git -c diff.noprefix=false diff -U0 --relative --src-prefix=a/ --dst-prefix=b/ "$base"..HEAD -- '*_test.go' 2>/dev/null | awk -F'\t' '
    /^\+\+\+ /      { f = substr($1, 7); next }
    /^@@ /           { split($0, h, " "); split(h[3], a, ","); ln = substr(a[1], 2) + 0; next }
    /^\+/            { if ($0 ~ /^\+func (Test|Fuzz)/) { fn = $0; sub(/^\+func /, "", fn); sub(/[(].*/, "", fn); if (fn != "TestMain") printf "%s\t%s\t%s\n", ln, fn, f } ln++ }')
  added=0; prov_bad=""; prov_nbad=0
  # Records are `line<TAB>func<TAB>file` so a path with spaces survives; TestMain
  # is the harness entry point, not a test, and carries no header.
  while IFS=$'\t' read -r prov_line prov_fn prov_file; do
    [[ -n "$prov_line" ]] || continue
    prov_id="${prov_file}:${prov_line} ${prov_fn}"
    added=$((added+1))
    phd_head=0; phd_i=$((prov_line-1)); phd_n=0
    phd_text=$(git show "HEAD:./$prov_file" 2>/dev/null | sed -n "1,$((prov_line-1))p")
    while (( phd_i >= 1 && phd_n < 12 )); do
      phd_l=$(printf '%s\n' "$phd_text" | sed -n "${phd_i}p")
      [[ "$phd_l" =~ ^[[:space:]]*// ]] || break
      if [[ "$phd_l" =~ provenance: ]]; then phd_head=1; break; fi
      phd_i=$((phd_i-1)); phd_n=$((phd_n+1))
    done
    if (( phd_head == 0 )); then
      prov_nbad=$((prov_nbad+1))
      (( prov_nbad <= 10 )) && prov_bad+="${prov_bad:+, }$prov_id"
    fi
  done <<<"$prov_funcs"
  if (( added == 0 )); then row "provenance-headers" NA "no test funcs added"
  elif (( prov_nbad == 0 )); then row "provenance-headers" PASS "$added added test funcs, each with its own provenance header"
  else row "provenance-headers" FAIL "$prov_nbad of $added added test funcs have no provenance header in the comment block above them: $prov_bad"; fi
else
  # NO HISTORY AND NO BASE ARE DIFFERENT ANSWERS, and the row used to give both
  # the same one. A repo with commits but no resolvable base is misconfigured
  # and stays a FAIL — the dimension went unmeasured and somebody must fix the
  # setup. A repo with NO COMMITS AT ALL cannot have changed-line provenance,
  # because there is no "changed" yet: that is the state prod-new leaves a
  # scaffold in at Phase 3, before the first commit exists, and failing it there
  # reports a defect about git history as though it were a defect in the code.
  # Same discriminator as the registries fix: answered-and-none, versus nothing
  # to answer with.
  # THREE STATES, NOT TWO. `git rev-parse HEAD` fails identically for a repo
  # with zero commits and for a tree git is not tracking at all, so the second
  # was handed the first one's message: "no commits yet", asserted about a
  # directory where git can say nothing whatsoever. Measured 2026-08-29 on an
  # instantiated template that was a plain copy rather than a clone -- the row
  # read NA "no commits yet" over a tree with no .git anywhere in it.
  #
  # The distinction is the one this file keeps re-learning. An initialised repo
  # with no commits is a POSITIVE fact: there are no changed lines, so there is
  # nothing to carry provenance. A tree with no git is the INSTRUMENT missing:
  # not "there are no changed lines" but "nobody can tell which lines changed".
  # Both stay NA rather than FAIL -- prod-new leaves a scaffold in the first
  # state at Phase 3 and must be able to reach FAIL 0 -- but they must not claim
  # the same thing, because only one of them measured anything.
  if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    row "provenance-headers" NA "not a git work tree -- provenance is a property of CHANGED LINES, and without git there is no way to know which lines changed. The instrument is missing, which is not a clean result: run this in the repository rather than in a copy of it"
  elif ! git rev-parse HEAD >/dev/null 2>&1; then
    row "provenance-headers" NA "no commits yet -- a tree with no history has no changed lines to carry provenance, so there is nothing to measure rather than something unmeasured"
  else
    row "provenance-headers" FAIL "no diff base resolves (tried origin/HEAD, origin/main, origin/master, main, master, origin/develop, develop) -- the repo HAS history, so this dimension went UNMEASURED, which is not the same as met"
  fi
fi

# --- 21. CI actually runs what the standard requires ------------------------
nfuzz=${#fuzzes[@]}
# NOT `grep -c ... || echo 0`. grep -c on a file that EXISTS with zero matches
# prints "0" AND exits non-zero, so the fallback fires too and the variable
# becomes "0\n0" -- which makes (( )) throw an arithmetic syntax error and
# leaves the row's evidence as a bare "0". Found the first time this probe ran
# against a repo that had a Makefile with no fuzz targets, which is the ordinary
# case for any repo not yet on the standard.
inmake=$(grep -c 'Fuzz[A-Za-z0-9_]*' Makefile 2>/dev/null | head -1)
inmake=${inmake:-0}
# Counting fuzz NAMES in the Makefile certifies nothing about CI: a variable
# listing every target satisfies it while no job on earth invokes them. The row
# is called ci-runs-fuzz, so it has to find the INVOCATION -- either a workflow
# step that fuzzes directly (`-fuzz=`), or one that calls a make target whose
# own recipe does. The make targets are resolved from the Makefile rather than
# guessed by name, because `fuzz`, `fuzz-guard` and `check-fast` are this
# repo's names, not the standard's.
fuzz_make_targets=$(awk '
  /^[a-zA-Z0-9_.\-]+:/ { split($0, a, ":"); cur = a[1]; next }
  /^\t/ && (/-fuzz[= ]/ || /Fuzz[A-Za-z0-9_]*/) { if (cur != "") print cur }
' Makefile 2>/dev/null | sort -u)
# RECONCILIACION (merge de fix/probe-defects-and-shared-selftest): este bloque
# COMPONE dos arreglos independientes que chocaron aca. No es "gano uno".
#   - la clausura de prerequisitos de make (abajo) viene de esta rama y quita un
#     FAIL FALSO medido en kraken-marketdata, donde el fuzz corre via `make verify`;
#   - el `grep_x` de la condicion viene de fix/probe-block-scalars-and-comment-stripping
#     y quita el defecto opuesto: un COMENTARIO que menciona `-fuzz=` compraba la fila.
# Quedarse con uno solo reintroduce el defecto del otro, en direcciones opuestas.
# A target whose RECIPE fuzzes is not the only way a workflow runs the fuzz lane:
# `verify: lint race fuzz` + a job that runs `make verify` is the same lane, and
# the recipe-only matcher called that "NO workflow invokes any of them".
# Measured on kraken-marketdata 2026-08-23: fuzz ran on every PR and this row
# read FAIL. A false FAIL is not the safe direction -- it trains people to widen
# the gate until it is gone. So expand UPWARD through prerequisite chains to a
# fixed point (bounded: Makefiles are shallow, and an unbounded loop in a probe
# is its own outage).
# Two traps, both caught by mutating this loop instead of reading it:
#  - `awk -v seeds="$multiline"` dies with "newline in string"; awk -v processes
#    escapes and rejects a literal newline. Seeds travel space-separated.
#  - `.PHONY: fuzz verify` parses as a rule whose prerequisites include `fuzz`,
#    so the closure "reached" .PHONY and the row proposed `make .PHONY`. Special
#    dot-targets are excluded: they are declarations, not lanes.
# make JOINS `\`-continued lines; the closure read one PHYSICAL line, so
# `verify: lint \` + `fuzz \` + `race` dropped verify and everything above it.
# Measured on a synthetic Makefile: seed [fuzz], closure [fuzz] where the
# correct answer is [fuzz verify ci]. Both that and `::` rules landed as the
# false FAIL this block was written to remove, and both were silent.
fold_makefile() { sed -e :a -e '/\\$/N; s/\\\n//; ta' Makefile 2>/dev/null; }

fuzz_reachable="$fuzz_make_targets"
for _ in 1 2 3 4 5 6; do
  # shellcheck disable=SC2086  # deliberate: collapse the newline-separated
  # seed list into one space-separated -v value; awk -v rejects a literal
  # newline ("newline in string").
  more=$(fold_makefile | awk -v seeds="$(echo $fuzz_reachable | tr '\n' ' ')" '
    BEGIN { n = split(seeds, sd, /[ \t]+/); for (i = 1; i <= n; i++) if (sd[i] != "") want[sd[i]] = 1 }
    /^[a-zA-Z0-9_.\-]+[ \t]*::?[^=]/ {
      # Double-colon rules split to an EMPTY prerequisite field on a naive
      # split(":"), so `verify:: fuzz lint` dropped verify and everything above
      # it -- the exact false FAIL this block exists to remove. Take everything
      # after the FIRST colon run instead of trusting field 2.
      t = $0; sub(/[ \t]*::?.*$/, "", t)
      if (t ~ /^\./) next
      rest = $0; sub(/^[^:]*::?[ \t]*/, "", rest)
      m = split(rest, pq, /[ \t]+/)
      for (j = 1; j <= m; j++) if (pq[j] != "" && (pq[j] in want)) print t
    }' 2>/dev/null | sort -u)
  new_reach=$(printf '%s\n%s\n' "$fuzz_reachable" "$more" | sort -u | sed '/^$/d')
  [[ "$new_reach" == "$fuzz_reachable" ]] && break
  fuzz_reachable="$new_reach"
done
fuzz_ci_evidence=""
# grep_x, NOT grep: a workflow COMMENT mentioning `-fuzz=` bought this row
# outright, and the row's whole claim is that fuzzing is EXECUTED in CI.
# Needed grep_x's `--` handling too, since the pattern starts with a dash.
if [[ -n "$(grep_x -- '-fuzz=' $wf)" ]]; then
  fuzz_ci_evidence="a workflow step fuzzes directly"
else
  while IFS= read -r mt; do
    [[ -z "$mt" ]] && continue
    if grep -rqE "make (--[a-z-]+ )*$mt( |\$|\")" $wf 2>/dev/null; then
      fuzz_ci_evidence="a workflow runs 'make $mt'"; break
    fi
  done <<<"$fuzz_reachable"
fi
if (( nfuzz == 0 )); then
  row "ci-runs-fuzz" FAIL "no fuzz targets exist, so nothing is wired: $inmake fuzz name(s) in Makefile"
elif [[ -z "$fuzz_ci_evidence" ]]; then
  row "ci-runs-fuzz" FAIL "$nfuzz fuzz target(s) and $inmake name(s) in the Makefile, but NO workflow invokes any of them — a name in a Makefile is not a lane"
elif (( inmake >= nfuzz )); then
  row "ci-runs-fuzz" PASS "$nfuzz target(s), all named in the Makefile, and $fuzz_ci_evidence"
else
  row "ci-runs-fuzz" FAIL "$inmake of $nfuzz fuzz targets named in the Makefile — the rest run nowhere ($fuzz_ci_evidence)"
fi
if [[ -n "${real_tags:-}" ]]; then
  # COMMENTS ARE STRIPPED BEFORE MATCHING. Found on re-canary 2026-08-23: a
  # comment written INTO pr.yaml, explaining that the lane runs with
  # `-tags=chaos`, satisfied this row for four commits -- prose about the gate
  # bought the gate, in the file the prose was describing. Same defect this
  # probe already fixed for artifact-provenance and secret-scan-all-triggers;
  # this sibling row was missed. Reproduced before fixing: a workflow whose
  # ONLY mention of the tag is a comment gave PASS.
  # EVERY tag's lane must be wired; the FAIL names each one that is not.
  il_wired=""; il_bad=""
  while IFS= read -r rt; do
    [[ -n "$rt" ]] || continue
    il_re=$(printf '%s' "$rt" | sed 's/[][\.*^$+?(){}|]/\\&/g')
    # The tag must be a WHOLE element of the list: `-tags=dbisolation,integration` wires both,
    # `-tags=integration_soak` wires neither `integration` nor `soak`. The space forms
    # (`-tags integration`, `-tags "unit integration"`) count; an UNQUOTED space list does not,
    # because its second word is a package argument, not a tag.
    il_pat="-tags[= ]+[\"']?([^[:space:],\"']*,)*${il_re}([\"',[:space:]]|$)|-tags[= ]+[\"']([^\"']*[[:space:],])?${il_re}([\"',[:space:]])|tags: *[\"']?([^[:space:],\"']*,)*${il_re}([\"',[:space:]]|$)"
    il_hits=$(grep -rlE -- "$il_pat" Makefile $wf 2>/dev/null || true)
    il_real=""
    while IFS= read -r f; do
      [[ -z "$f" ]] && continue
      # drop comment bodies, then look again in what is left
      stripped=$(sed 's/#.*$//' "$f" 2>/dev/null || true)
      if grep -qE -- "$il_pat" <<<"$stripped"; then
        il_real="$f"; break
      fi
    done <<<"$il_hits"
    if [[ -n "$il_real" ]]; then
      il_wired+="${il_wired:+, }'$rt' into ${il_real#./}"
    elif [[ -n "$il_hits" ]]; then
      il_bad+="${il_bad:+; }'$rt' appears ONLY inside comments ($(echo "$il_hits" | tr '\n' ' ' | sed 's/ *$//')) — prose about a lane is not a lane"
    else
      il_bad+="${il_bad:+; }'$rt' lane exists but no make target or CI job runs it"
    fi
  done <<<"$real_tags"
  if [[ -z "$il_bad" ]]; then
    row "ci-runs-integration-lane" PASS "lane(s) wired: $il_wired"
  else
    row "ci-runs-integration-lane" FAIL "$il_bad${il_wired:+ (wired: $il_wired)}"
  fi
fi
# The probe VENDORS ITSELF into scripts/, and the line you are reading contains
# the string "changed-line" -- so the old matcher passed this row in every repo
# that installed the standard, by finding its own source. A gate that certifies
# itself is worse than an absent one: it reports green for the exact repos that
# just adopted it and have wired nothing yet. Measured on kraken-marketdata
# 2026-08-23: the only matching file was scripts/verify-standard.sh.
# The probe's own file is therefore excluded, and the row now carries the list
# of files that DID match as its evidence, so a PASS names what wired it.
# Excluding the probe's own copy closed the pure self-reference, but the
# `scripts` arm still passed on a file's mere PRESENCE -- a repo that copies in
# changed-line-coverage.sh and wires it into no workflow got a PASS naming that
# script. That is the citation-vs-tombstone trap this same file refuses for
# `fitness-functions`, and two rows in one probe cannot answer the same
# question opposite ways. So the INVOCATION must appear in a workflow or the
# Makefile; a script under scripts/ is corroborating evidence, never the whole
# case.
cl_invoked=$(grep_x 'diff-cover|patch coverage|changed-line' Makefile $wf \
             | grep -vF "$(basename "$PROBE_SELF")" || true)
cl_hits=$(grep_x 'diff-cover|patch coverage|changed-line' Makefile $wf scripts \
          | grep -vF "$(basename "$PROBE_SELF")" || true)
if [[ -n "$cl_invoked" ]]; then
  row "changed-line-coverage" PASS "changed-line signal wired in $(echo "$cl_hits" | tr '\n' ' ' | sed 's/ *$//')"
else
  if [[ -n "$cl_hits" ]]; then
    row "changed-line-coverage" FAIL "a changed-line script exists ($(echo "$cl_hits" | tr '\n' ' ' | sed 's/ *$//')) but NO workflow or Makefile target invokes it — a file with that name is not a measurement"
  else
    row "changed-line-coverage" FAIL "changed-line coverage (every tier's SIGNAL) is measured nowhere — the probe's own vendored copy does not count as wiring"
  fi
fi

# revision_stamp_kind -> ldflags | build-arg | makefile | no
#
# Where can a build put a revision into the shipped binary? It used to look ONLY
# under docker/, so a repo whose Dockerfile lives at the root (the Go default,
# and what `docker build .` finds) was reported as "no ldflags path exists"
# although its Dockerfile carried `-ldflags="... -X ${VERSION_PKG}.Commit=${GIT_SHA}"`
# (falcon-xyz-perps-service: a false FAIL). Now every Dockerfile wherever it
# lives (root, docker/, build/, deploy/, or `*.Dockerfile`, to depth 3) is read.
#   - the package in `-X <pkg>.<Var>=` may be a shell/make variable
#     (`${VERSION_PKG}`, `$(PKG)`), because Dockerfiles parameterise it;
#   - comments are stripped by grep_x, so a commented-out stamp is no stamp;
#   - the word `ldflags` alone is still not a stamp (`-ldflags="-s -w"`);
#   - a Makefile `-X` stamp counts ONLY when the repo has no Dockerfile at all
#     (binaries built by make): when an image is the artifact, a stamp the image
#     build never sees ships revision="" and must not be credited.
revision_stamp_kind() {
  local _df=() _f
  while IFS= read -r _f; do _df+=("$_f"); done < <(find . -maxdepth 3 \( -path ./.git -o -path ./vendor -o -path '*/node_modules' \) -prune -o -type f \
    \( -name 'Dockerfile' -o -name 'Dockerfile.*' -o -name '*.Dockerfile' -o -name '*.dockerfile' \) -print 2>/dev/null | sort)
  local _xre='-X[[:space:]=]+[A-Za-z0-9_./${}()-]+\.[A-Za-z0-9_]+=[A-Za-z0-9_${(/.-]'
  if (( ${#_df[@]} > 0 )); then
    if [[ -n "$(grep_x -- "$_xre" ${_df[@]+"${_df[@]}"})" ]]; then echo ldflags
    elif [[ -n "$(grep_x 'GIT_SHA' ${_df[@]+"${_df[@]}"})" ]]; then echo build-arg
    else echo no; fi
  elif [[ -n "$(grep_x -- "$_xre" Makefile docker build 2>/dev/null)" ]]; then echo makefile
  else echo no; fi
}

# --- 22. reproducibility / operational determinism (restored dimension) -----
# Probe the EFFECT: a revision that CAN be non-empty in the shipped artifact.
# An earlier version passed on the mere presence of the wiring while every image
# CI built shipped revision="" — .dockerignore excluded .git, so -buildvcs had
# nothing to stamp and no --build-arg path existed. That false green is exactly
# what this dimension is now checked against.
if grep -rqE "commit|git_sha|config_version|schema_version|build_info" observability/*.yaml observability/*.md 2>/dev/null; then
  stampable="unknown"
  if [[ -f .dockerignore ]] && grep -qxE '\.git/?' .dockerignore; then
    # TWO DEFECTS IN ONE LINE. Plain `grep`, so a Dockerfile COMMENT bought the
    # row; and the WORD `ldflags` is not a stamp -- `-ldflags="-s -w"` strips
    # symbols and sets nothing, so the image ships revision="" while this row
    # reports the revision as stampable. An `-X <pkg>.<Var>=` assignment is what
    # makes it a stamp, and GIT_SHA stays a separate, sufficient build-arg path.
    stampable=$(revision_stamp_kind)
  else stampable="buildvcs"; fi
  case "$stampable" in
    no) row "operational-determinism" FAIL "signals declare a revision but .dockerignore excludes .git and no ldflags path exists — every image ships revision=\"\"" ;;
    *)  row "operational-determinism" PASS "versions surfaced; revision stampable via $stampable" ;;
  esac
else row "operational-determinism" FAIL "Output=F(code,config,state,inputs): the four versions are not surfaced — replay cannot reproduce prod"; fi

# --- 23. load / stress / soak (dimension 25) --------------------------------
#
# THE QUESTION THIS ASKS THAT NO ROW ABOVE ASKS: at what arrival rate does this
# system stop keeping up, and how far is that point from the peak it is
# expected to serve?
#
# The `benchmarks` row (dimension 10, above) does NOT answer it, and the
# difference is mechanical rather than a matter of emphasis. That row runs
# `go test -run='^$' -bench=. -benchtime=10x`: one operation, ten iterations, no
# concurrency, no queue. A system can hold a perfectly flat ns/op while its
# saturation point sits BELOW its expected peak, because saturation is a
# property of contention and of coherency traffic, not of per-operation cost.
# Gunther's Universal Scalability Law (Guerrilla Capacity Planning, 2007) is
# that argument in closed form -- C(N) = N / (1 + a(N-1) + bN(N-1)) -- where the
# serialization coefficient `a` and the crosstalk coefficient `b` are the only
# terms that decide where the throughput curve turns over, and BOTH vanish at
# N=1. A benchmark at N=1 measures neither. That is why a green `benchmarks`
# row has never been evidence about capacity, and why this dimension is
# separate rather than an extra assertion inside that one.
#
# WHY THE ARTIFACT IS A DOCUMENT. The saturation point is only meaningful
# against a hardware shape and an expected peak, and both of those are
# declarations a human owns -- no test can derive them. So dimension 25's
# evidence is benchmarks/load/baseline.md, written by whoever ran the load, and
# the spec's `load_baseline.margin_target` is what that document is scored
# against.
#
# WHICH MEANS THIS ROW IS CHECKED HARDER THAN A TEST-BACKED ONE, not more
# softly. A prose artifact is the easiest thing in this framework to satisfy
# dishonestly: a sentence saying "we never found the saturation point" contains
# the word `saturation`, and a keyword grep is this file's oldest and most
# repeated defect -- `grep -qi "reconcil"` satisfied by a comment saying
# reconciliation is absent, the `mutation` keyword search satisfied by typing
# the word, `grep -rqi "sbom\|syft"` green for weeks in a repo whose sbom job
# had never once succeeded. All three shipped. Three guards separate this row
# from that habit:
#
#   1. FIELD SHAPE, NOT WORD PRESENCE. Every value must sit on a `key: value`
#      line and must START with its number. `saturation point: not measured
#      yet` fails, and so does a paragraph about the saturation point, because
#      neither puts a number where the number belongs.
#   2. THE MARGIN IS COMPARED, NOT READ. The document's headroom is checked
#      against `load_baseline.margin_target` in the spec, so a document
#      recording 1.1x against a declared 3x target is a FAIL naming both
#      numbers -- not a PASS for having a margin line.
#   3. THE MEASUREMENT CARRIES AN AGE, READ FROM INSIDE THE DOCUMENT. Never
#      from the file's mtime: a clone stamps every file with the checkout time,
#      so an mtime freshness check reports a three-year-old baseline as zero
#      days old on every CI runner -- fail-open, silently, on exactly the
#      machine that gates the merge.
#
# WHAT A PASS HERE DOES NOT PROVE, stated plainly rather than left to be
# inferred: that the load test was ever run. This row reads a document a human
# writes, and it cannot distinguish a measured number from a typed one. The
# date, the field shape and the comparison raise the cost of a lie; they do not
# remove it. The honest ceiling is that a CI load lane should WRITE this file,
# at which point the row is reading a machine's output -- that is stage 2 work
# and it is not done here, so nobody should read this row as more than
# "somebody committed a measurement that meets the target, recently".
LOAD_BASELINE="benchmarks/load/baseline.md"
# 30 days, and the number is a policy choice rather than a discovery: a load
# baseline decays because the SYSTEM changes, not because the file ages, and
# nothing here can measure that. A month is short enough that a quarter's worth
# of drift cannot hide behind it and long enough that a repo is not re-running
# load on every release. A repo that genuinely needs a different window changes
# it by declining the dimension with the reason, not by editing this constant
# in its vendored copy -- a threshold edited per repo is a threshold nobody can
# reason about across repos.
LOAD_MAX_AGE_DAYS=30

# load_field reads ONE declared field out of the load baseline document.
#
# The grammar is narrow, and it is written down here rather than left implied:
#
#     [ -*> ] [**] <key> [**] : <value>
#
# A leading bullet, blockquote marker or bold decoration is allowed because
# real markdown carries them; the key matches case-insensitively; everything
# after the FIRST colon is the value; the first matching line in the file wins.
#
# A markdown TABLE CELL is deliberately not a field: `| saturation point |
# 12000 rps |` yields nothing, because a two-cell row has no colon and
# accepting it would mean accepting "the key appears somewhere on a line",
# which is the keyword grep this row exists to refuse.
#
# The key regex is PARENTHESISED before it is embedded. Callers pass
# alternations (`(measured|date)`), and unparenthesised alternation would
# escape the surrounding context entirely -- `\**a|b\**[[:space:]]*:` matches a
# bare `a` anywhere on the line, with no colon required. That is a
# fail-OPEN precedence bug, so the group is applied here where every caller
# gets it rather than in each caller where one will eventually forget.
load_field() { # load_field <key-extended-regex> -> the field's value, or empty
  # The `s/^\*+//` is load-bearing. Both markdown styles reach this function:
  #
  #   - **measured**: 2026-08-29    colon OUTSIDE the bold -> value "2026-08-29"
  #   - **measured:** 2026-08-29    colon INSIDE the bold  -> value "** 2026-08-29"
  #
  # and the second is the one a human writes, because every neighbouring line in
  # the generated baseline uses it (`- **Toolchain:** ...`, `- **Host:** ...`).
  # Without the strip the caller anchors on ^[0-9]{4}- , misses, and reports
  # "carries no parseable measurement date" -- the SAME message as a file with
  # no date at all, about a file whose date is sitting right there.
  #
  # Measured 2026-08-29: sweep.sh emitted the field in the inside-the-bold style
  # and the row failed exactly that way, on a baseline `make load` had just
  # written seconds earlier.
  #
  # Stripping leading asterisks cannot swallow a real value: no value this
  # document accepts begins with '*'.
  grep -aiE "^[[:space:]]*[-*>]?[[:space:]]*\**(${1})\**[[:space:]]*:" "$LOAD_BASELINE" 2>/dev/null \
    | head -1 | sed -E 's/^[^:]*:[[:space:]]*//; s/^\*+[[:space:]]*//; s/[[:space:]]+$//'
}

# load_margin_norm normalises a headroom expression to "<kind> <number>", so
# the document and the spec's target are COMPARED rather than string-matched.
#
# Two kinds are accepted and they are not interchangeable: `3.2x` is a FACTOR
# over expected peak, `220%` is a PERCENTAGE of it. Coercing one into the other
# would let a measured 1.5x satisfy a declared 120% target, which is arithmetic
# on two different quantities dressed up as a comparison -- so a mismatch is a
# FAIL that says so, never a silent conversion.
#
# ANCHORED AT THE START of the value, which is the whole guard: "aiming for 3x
# eventually" does not normalise, because the number that describes a
# measurement has to BE the measurement rather than a number in a sentence
# about one.
load_margin_norm() { # load_margin_norm <text> -> "factor N" | "percent N" | empty
  local t; t="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
  if   [[ "$t" =~ ^([0-9]+(\.[0-9]+)?)x ]]; then printf 'factor %s' "${BASH_REMATCH[1]}"
  elif [[ "$t" =~ ^([0-9]+(\.[0-9]+)?)% ]]; then printf 'percent %s' "${BASH_REMATCH[1]}"
  fi
}

# load_age_days turns the document's declared measurement date into a whole
# number of days.
#
# python3, not `date -d`: BSD date (every macOS developer machine running this
# probe) rejects `-d`, and GNU date (every Linux CI runner) rejects `-j -f`, so
# a shell-date implementation is right on exactly one of the two machines that
# matter and silently yields an empty age on the other. An empty age is the
# fail-open shape -- it reads as "no verdict" to a careless caller -- so the
# caller below treats a non-integer as a FAIL rather than as fresh.
#
# UTC, matching the evidence record at the bottom of this file, so a run at
# 23:00 in one timezone and 01:00 in the next do not disagree about the age of
# the same file by a day. Future dates come back NEGATIVE on purpose: they are
# a stamp no run could have produced, and the caller refuses them instead of
# rounding them to fresh.
load_age_days() { # load_age_days <YYYY-MM-DD> -> whole days since that date, or empty
  python3 - "$1" <<'PYAGE' 2>/dev/null
import datetime, sys
try:
    d = datetime.date.fromisoformat(sys.argv[1])
except ValueError:
    sys.exit(1)
print((datetime.datetime.now(datetime.timezone.utc).date() - d).days)
PYAGE
}

# The three rows of this section are FUNCTIONS, called immediately below, for
# the reason classify_mutation_result, extract_real_tag and spec_field are:
# _shared/probes/load-rows-selftest.sh drives THESE against scratch fixture
# directories, in every verdict each can produce. A selftest that restates the
# branch logic tests the restatement, and a selftest that greps this file for
# the branch cannot tell a branch that works from a branch that is dead.
load_baseline_row() {
  # NA IS "UNASKED", NEVER "ANSWERED". Both NA paths below are about the
  # QUESTION not having been put to this repo -- a ratified decline, or a spec
  # written before dimension 25 existed. Neither is evidence about capacity,
  # and the evidence strings say so, because an N/A that reads like a pass is
  # how a dimension quietly leaves the standard.
  if declined "load_baseline"; then
    row "load-baseline" NA "ratified decline in $SPEC -- capacity is UNMEASURED here by a recorded decision, not by evidence"
    return
  fi
  local has_block=0 has_dir=0 engaged_by
  grep -qE '^load_baseline:' "$SPEC" 2>/dev/null && has_block=1
  [[ -d benchmarks/load ]] && has_dir=1
  if (( has_block == 0 && has_dir == 0 )); then
    row "load-baseline" NA "spec predates dimension 25: no load_baseline block in $SPEC and no benchmarks/load/ -- this repo has never been ASKED for a saturation point, which is not the same as having answered"
    return
  fi
  # Two independent ways in, and the evidence names which one fired, because
  # "you owe a load baseline" is an unhelpful finding if the reader cannot see
  # what created the obligation.
  if (( has_block )); then engaged_by="load_baseline: declared in $SPEC"
  else engaged_by="benchmarks/load/ exists in this repo"; fi

  if [[ ! -f "$LOAD_BASELINE" ]]; then
    row "load-baseline" FAIL "$engaged_by, but $LOAD_BASELINE does not exist -- the artifact this dimension is scored on is missing (run \`make load\` on the machine this service will run on -- prod-new Phase 3 mints this artifact and the number is only meaningful for the hardware that produced it, which is why no baseline ships in the template)"
    return
  fi

  # THE TARGET IS CHECKED BEFORE THE DOCUMENT IS PARSED, on purpose. A measured
  # margin with nothing to meet is a number, not a gate, and reporting the
  # document's shortcomings first would send the reader to edit the file that
  # is fine -- the same misattribution implemented_row was fixed for when it
  # blamed a decayed spec for a build failure elsewhere in the repo.
  local target target_norm
  target="$(spec_field load_baseline margin_target)"
  if placeholder_value "$target"; then
    row "load-baseline" FAIL "$LOAD_BASELINE exists but $SPEC declares no load_baseline.margin_target (got '${target:-<absent>}') -- a measured headroom with no committed target is a number nobody can fail"
    return
  fi
  target_norm="$(load_margin_norm "$target")"
  if [[ -z "$target_norm" ]]; then
    row "load-baseline" FAIL "load_baseline.margin_target in $SPEC is '$target' -- it must START with the number, as 3x (factor over expected peak) or 300% (percentage of it), so the probe compares quantities instead of strings"
    return
  fi

  local measured age
  measured="$(load_field 'measured([_ ](at|on))?|measurement[_ ]date|date')"
  if [[ ! "$measured" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2}) ]]; then
    row "load-baseline" FAIL "$LOAD_BASELINE carries no parseable measurement date: wanted a 'measured: YYYY-MM-DD' field, got '${measured:-<no such field>}' -- and the file's mtime is NOT a fallback, because a clone stamps it with the checkout time and would report any baseline as fresh"
    return
  fi
  measured="${BASH_REMATCH[1]}"
  age="$(load_age_days "$measured")"
  if [[ ! "$age" =~ ^-?[0-9]+$ ]]; then
    row "load-baseline" FAIL "could not compute the age of $LOAD_BASELINE from its declared date '$measured' -- a freshness check that produced no age must not report freshness (is python3 on PATH? is the date real, e.g. 2026-02-31?)"
    return
  fi
  if (( age < 0 )); then
    row "load-baseline" FAIL "$LOAD_BASELINE says it was measured on $measured, $(( -age )) day(s) in the FUTURE -- no run produced that stamp, so the date is typed rather than measured and the freshness of everything under it is unknown"
    return
  fi
  if (( age > LOAD_MAX_AGE_DAYS )); then
    row "load-baseline" FAIL "$LOAD_BASELINE was measured on $measured, $age day(s) ago (limit ${LOAD_MAX_AGE_DAYS}) -- a stale capacity measurement describes a system that no longer exists; re-run the load lane or decline the dimension with the reason"
    return
  fi

  local sat
  sat="$(load_field 'saturation[_ -]?point')"
  if placeholder_value "$sat" || [[ ! "$sat" =~ ^[0-9] ]]; then
    row "load-baseline" FAIL "$LOAD_BASELINE declares no saturation point: wanted 'saturation point: <number> <unit>' with the value STARTING at the number, got '${sat:-<no such field>}' -- prose about the saturation point is the keyword-grep form this row exists to refuse"
    return
  fi

  local margin margin_norm mkind mval tkind tval
  margin="$(load_field 'margin|headroom')"
  margin_norm="$(load_margin_norm "$margin")"
  if [[ -z "$margin_norm" ]]; then
    row "load-baseline" FAIL "$LOAD_BASELINE declares no parseable margin: wanted 'margin: <number>x' or 'margin: <number>%', got '${margin:-<no such field>}' -- without it the saturation point is a number with nothing to compare it to"
    return
  fi
  read -r mkind mval <<<"$margin_norm"
  read -r tkind tval <<<"$target_norm"
  if [[ "$mkind" != "$tkind" ]]; then
    row "load-baseline" FAIL "$LOAD_BASELINE reports the margin as a $mkind ('$margin') while $SPEC declares the target as a $tkind ('$target') -- these are different quantities and comparing them would be arithmetic dressed as a verdict; state both the same way"
    return
  fi
  if awk -v a="$mval" -v b="$tval" 'BEGIN{ exit !(a+0 >= b+0) }'; then
    row "load-baseline" PASS "saturation $sat; margin $margin meets the declared target $target; measured $measured ($age day(s) old, limit $LOAD_MAX_AGE_DAYS)"
  else
    row "load-baseline" FAIL "$LOAD_BASELINE reports a margin of $margin against the declared target $target -- the measured headroom does not meet what $SPEC commits to; that is a capacity finding, not a reason to lower the target"
  fi
}
load_baseline_row

# --- 24. error handling as a fitness function (Yuan et al., OSDI 2014) ------
#
# THE FINDING THIS ROW IS BUILT ON, with its numbers, because the numbers are
# the argument. "Simple Testing Can Prevent Most Critical Failures: An Analysis
# of Production Failures in Distributed Data-Intensive Systems" (Yuan, Luo,
# Zhuang, Rodrigues, Zhao, Zhang, Jain, Stumm; OSDI 2014) studied 198 randomly
# sampled user-reported failures across Cassandra, HBase, HDFS, MapReduce and
# Redis:
#
#   * 92% of the CATASTROPHIC failures resulted from incorrect handling of
#     non-fatal errors that the software had ALREADY EXPLICITLY SIGNALLED. The
#     error was detected. The handler is what took the cluster down.
#   * 58% of those catastrophic failures would have been caught by testing the
#     error-handling code alone -- no distributed reasoning, no exotic
#     interleaving, no fault injection into the network.
#   * 35% of them fall into three patterns a reader can spot without running
#     anything: the handler is empty or only logs, the handler body is a
#     TODO/FIXME, or the handler over-catches and aborts the process.
#
# That last group is what makes this a FITNESS FUNCTION rather than a test.
# Those three shapes are properties of the SOURCE, so they belong with the
# import bans and the wall-clock ban of dimension 3: checked by a script the
# probe RUNS, not by a reviewer remembering to look.
#
# WHY THE PROBE DOES NOT IMPLEMENT THE CHECK ITSELF. What counts as an
# over-catch, and which packages are allowed to abort, are repo-specific facts
# -- a composition root SHOULD exit on a failed dependency, and a decision core
# never should. A single expression baked into this vendored file would either
# fire on the correct case (and get widened until it is gone -- the fate this
# framework names explicitly) or be loose enough to certify nothing. So the
# rule lives in the repo, at scripts/error-handling-fitness.sh, and the probe
# does what it does everywhere else: runs the gate, and refuses to describe an
# unrun gate as a clean one.
#
# THE VACUOUS FORMS, named so they are recognisable when someone proposes one:
#
#   - a fitness script that exits 0 having scanned ZERO files. That is the
#     shape this file has shipped three separate times, and it is the script's
#     own obligation to fail loudly on an empty match set -- prod-bootstrap's
#     plan task for this script carries that requirement, and this row cannot
#     see it from outside.
#   - a script present but NOT EXECUTABLE. In CI that is a step that exists in
#     the workflow and never runs.
#   - this row reading the script's PRESENCE instead of its exit status, which
#     would make it a filename check with a paper's name attached.
#
# The first is the script's to refuse; the second and third are what the
# branches below refuse.
EHF="scripts/error-handling-fitness.sh"
error_handling_fitness_row() {
  if [[ ! -e "$EHF" ]]; then
    row "error-handling-fitness" NA "no $EHF -- this repo's scaffold predates the error-handling fitness function (Yuan et al., OSDI 2014: 92% of catastrophic failures come from the handler, not from the error). prod-bootstrap's gap report owes it as a plan task; this NA means UNASKED, never answered"
    return
  fi
  if [[ ! -x "$EHF" ]]; then
    # Deliberately NOT rescued by running it through `bash`. This probe could;
    # CI cannot, because CI invokes it as a program, and a lane that cannot
    # start is indistinguishable from a lane that passed. Certifying it clean
    # from a path CI does not take is the same false green as a required check
    # skipped by a failed `needs:` counting as PASSED.
    row "error-handling-fitness" FAIL "$EHF exists but is not executable ($(ls -l "$EHF" 2>/dev/null | awk '{print $1}')) -- the mode bit is the difference between a gate and a workflow step that reports success without running; chmod +x it"
    return
  fi
  # THE WIRING, merged in 2026-08-27 from the deferred wiring-rows fragment
  # (proposals/2026-08-27-probe-wiring-rows/, now landed and deleted). It was
  # filed as a separate same-named row and could not be landed as one: two rows
  # sharing a dimension name break this file's report and its not-probed
  # derivation, so the check belongs HERE, in the one row that name has.
  #
  # WHY IT IS NEEDED AT ALL, since `cheap-gate` already exists and this row
  # already EXECUTES the script. `cheap-gate` greps for `^check-fast:` in the
  # Makefile: it answers "is there a cheap gate", never "does the cheap gate
  # still run the checks people believe it runs". And this row running the
  # script itself proves the script works -- from a path CI does not take. So
  # deleting the `$(MAKE) error-handling-fitness` line from check-fast's recipe
  # left BOTH of them green while the gate no longer ran in the only place that
  # gates anything. That is the exact shape this probe exists to refuse
  # everywhere else, and it is why the check is the recipe's, not the script's.
  #
  # CHECK-FAST'S OWN RECIPE, extracted first, and NOT a grep over the whole
  # Makefile. Measured while writing this row: the whole-file grep passed after
  # `$(MAKE) error-handling-fitness` was deleted from check-fast, because the
  # standalone `error-handling-fitness:` target's own recipe line still matched.
  # The row certified "wired into the cheap gate" over a gate the cheap gate no
  # longer ran -- which is this file's defining defect, committed by a row added
  # to prevent it.
  #
  # awk from `^check-fast:` to the first line that is neither blank nor
  # tab-indented, which is exactly where a make recipe ends.
  #
  # A THIRD REPAIR, FOUND WHILE LANDING and not in the fragment: the recipe's
  # own COMMENTS are stripped before matching. Without that, commenting the
  # invocation out -- `#\t$(MAKE) error-handling-fitness`, the single most
  # likely way a gate actually gets disabled in a hurry -- left the row PASSing
  # over a recipe make would not run. It is the same defect the fragment
  # already recorded inside the alert fence ("a mention is not a citation"),
  # one file over. Stripping fails CLOSED: a real invocation carrying a
  # trailing comment keeps matching, and anything hidden behind a `#` stops.
  local _cf
  _cf="$(awk '/^check-fast:/{f=1;next} f && /^[^\t]/ && NF{f=0} f' Makefile 2>/dev/null | sed 's/#.*$//')"
  if ! grep -qE '(\$\(MAKE\) error-handling-fitness|scripts/error-handling-fitness\.sh)' <<<"$_cf"; then
    row "error-handling-fitness" FAIL "$EHF exists but check-fast's OWN RECIPE does not invoke it -- a fitness function nothing invokes is a file, not a gate; and note this is read from the recipe, never from the whole Makefile, where the standalone error-handling-fitness: target's own line keeps matching after the cheap gate stops calling it"
    return
  fi
  # Only now the landed behaviour: RUN it, and refuse to describe an unrun gate
  # as a clean one. Wiring first, because a gate that is green in this probe and
  # absent from the cheap gate is the more flattering of the two failures.
  local out rc first
  out="$("$EHF" 2>&1)"; rc=$?
  if (( rc == 0 )); then
    first="$(printf '%s\n' "$out" | grep -m1 -aE '[^[:space:]]' | cut -c1-90)"
    row "error-handling-fitness" PASS "check-fast's recipe invokes it AND $EHF EXECUTED clean this run (exit 0): ${first:-no output}"
  else
    # An evidence-free FAIL is the worst output this probe can produce -- it
    # names no defect, so the only available "fix" is to soften the probe. A
    # script that reds silently still gets a finding with its exit status in it.
    first="$(printf '%s\n' "$out" | grep -m1 -aE '[^[:space:]]' | cut -c1-120)"
    row "error-handling-fitness" FAIL "$EHF is RED (exit $rc): ${first:-no output at all, which is itself a defect in the fitness script -- a gate must name what it rejected}"
  fi
}
error_handling_fitness_row

# --- 25. deterministic simulation (dimension 27) -- ADVISORY, CANNOT FAIL ---
#
# WHAT THE LANE IS. A deterministic simulation runs the whole system inside a
# single simulated world: one seeded PRNG drives every scheduling and fault
# decision, time is a variable the harness advances rather than a clock, and
# the network, the disks and the peers are models the test can partition, stall
# and crash at will. The payoff is that a failing SEED is a reproducible
# distributed bug -- replay it and get the identical interleaving, which is the
# one thing ordinary concurrency testing cannot offer. FoundationDB is the
# reference implementation (Zhou et al., "FoundationDB: A Distributed Unbundled
# Transactional Key Value Store", SIGMOD 2021, §4 -- the simulator was built
# BEFORE the database it tests); TigerBeetle's VOPR runs the same idea
# continuously over seed space.
#
# WHY THIS ROW CANNOT FAIL, AND EXACTLY WHAT WOULD CHANGE THAT.
#
# Nothing in this framework has yet had a defect found by a simulation lane. A
# gate that can turn a build red before it has ever caught anything buys one
# thing: the appearance of coverage. This file's own history is the whole
# argument -- every vacuous row it has had to remove (`grep -qi "reconcil"`,
# the `mutation` keyword search, `grep -rqi "sbom\|syft"`) began as a real
# requirement nobody could satisfy honestly yet, and was therefore satisfied
# dishonestly. A red row that cannot be earned is a red row that gets argued
# down into a keyword.
#
# So this row REPORTS and does not gate, and it is promoted on a checkable
# condition rather than on a date: when stage 1's sim lane has produced its
# first real finding -- a seed that reproduced a defect no other lane caught --
# whoever has that seed converts this into a FAIL-capable row and cites it
# here. Until then PASS means "a lane is present", NA means "there is no lane",
# and NEITHER is a claim that this system was ever simulated.
#
# ONE MECHANICAL NOTE, because it would otherwise break the promise above by
# accident: `row` converts a PASS carrying EMPTY evidence into a FAIL. Both
# evidence strings below therefore begin with a literal, so no combination of
# detections can produce an empty one and hand this row a failing branch it is
# not supposed to have.
simulation_advisory_row() {
  local has_target=0 has_dir=0 missing=""
  # `^sim:` is the TARGET, not the word. A `.PHONY: sim` line names it without
  # defining it, and a Makefile that only declares the phony has no recipe to
  # run -- the same distinction the secret-scan row had to learn between a job
  # DEFINITION and a mention of one.
  grep -qE '^sim:' Makefile 2>/dev/null && has_target=1
  [[ -d verification/simulation ]] && has_dir=1
  if (( has_target && has_dir )); then
    row "simulation-advisory" PASS "sim lane present (advisory): a 'sim:' target in the Makefile and verification/simulation/ ($(find verification/simulation -type f 2>/dev/null | wc -l | tr -d ' ') file(s)) -- PRESENCE ONLY; this row executes no seed and gates nothing"
  else
    (( has_target )) || missing="no 'sim:' target in the Makefile"
    (( has_dir ))    || missing="${missing:+$missing; }no verification/simulation/"
    row "simulation-advisory" NA "no deterministic simulation lane ($missing) -- dimension 27 is ADVISORY: this row cannot FAIL until a sim lane has caught a defect no other lane did, and until then an absent lane is a gap in the roadmap, not in this repo"
  fi
}
simulation_advisory_row

# --- 26. crash-only state identity (Candea & Fox, HotOS IX 2003) ------------
#
# Landed 2026-08-27 from the deferred wiring-rows fragment. Like the wiring
# check merged into section 24, this row probes the EFFECT and not the file:
# scripts/kill-durability.sh existing says nothing about what it asserts.
#
# The scenario itself needs docker and cannot run from this probe, so what is
# probed is the two things that CAN be checked here: that the assertion is
# present in the scenario at all, and -- via the wiring above and the scenario's
# own selftest -- that its logic can still fail. The first is the one that
# decays silently: the scenario runs in exactly one CI job, so a renamed
# /healthz field shows up there and nowhere else.
#
# THE `else` BRANCH IS A REPAIR MADE WHILE LANDING, not part of the fragment.
# The fragment guarded the whole block with `if [[ -f scripts/kill-durability.sh ]]`
# and emitted nothing when the file was absent. Under this file's own
# SILENCE-IS-NOT-A-VERDICT derivation (see below) an unemitted name becomes
# `FAIL not probed`, so a repo that has never been asked for a kill scenario
# would have gone red on a row that never ran. NA means UNASKED here, exactly as
# it does on error-handling-fitness -- never "fine".
KILL_DURABILITY="scripts/kill-durability.sh"
crash_only_state_row() {
  if [[ ! -f "$KILL_DURABILITY" ]]; then
    row "crash-only-state-identity" NA "no $KILL_DURABILITY -- this repo's scaffold predates the crash-only kill scenario (Candea & Fox, HotOS IX 2003). prod-bootstrap's gap report owes it as a plan task; this NA means UNASKED, never answered"
    return
  fi
  if grep -q 'assert_state_identical' "$KILL_DURABILITY" 2>/dev/null; then
    row "crash-only-state-identity" PASS "the kill scenario compares reconstructed state across the crash (assert_state_identical in $KILL_DURABILITY), not only durable records"
  else
    row "crash-only-state-identity" FAIL "$KILL_DURABILITY asserts records survived but never that replaying them reconstructs the same state (no assert_state_identical) -- a boot that read every byte back and rebuilt the state wrong passes it"
  fi
}
crash_only_state_row

# --- 27. differential observability (Huang et al., HotOS 2017) --------------
#
# Landed 2026-08-27 from the deferred wiring-rows fragment.
#
# The alert is the artifact; what makes it REAL is that its client half is a
# series this service does not emit. That is the property to check, and it is
# the one that will be got wrong -- substituting a self-emitted series for the
# client vantage produces an expression that parses, evaluates, and never fires.
#
# NO `WARN` VERDICT, deliberately: row() tallies PASS, FAIL and NA and nothing
# else, so a WARN would render in the table and be counted in none of them --
# invisible under this probe's own `FAIL 0` bar. A verdict the summary cannot
# see is the vacuous form of a row.
#
# The test below is mechanical and fails CLOSED: it requires the alert's
# expression to cite at least one metric identifier that is NOT in
# emitted-metrics.yaml. An extractor that stopped matching finds no external
# series and the row FAILs, rather than passing over an expression it never
# read.
#
# THE `else` BRANCH IS THE SAME REPAIR AS SECTION 26's: the fragment emitted no
# row at all when either file was missing, which this file's derivation turns
# into `FAIL not probed` for every repo without an alert manifest.
differential_observability_row() {
  if [[ ! -f observability/alerts.md || ! -f observability/emitted-metrics.yaml ]]; then
    local _miss=""
    [[ -f observability/alerts.md ]]             || _miss="no observability/alerts.md"
    [[ -f observability/emitted-metrics.yaml ]]  || _miss="${_miss:+$_miss; }no observability/emitted-metrics.yaml"
    row "differential-observability" NA "$_miss -- there is no alert manifest to read a client vantage out of, so this repo has never been ASKED for one (Huang et al., HotOS 2017). UNASKED, never answered"
    return
  fi
  # the alert's own section, from its heading to the next one
  local _gray _declared _external=0 _m
  _gray="$(awk '/^## .*([Gg]ray.?[Ff]ail|DifferentialObservability)/{f=1;print;next} /^## /{f=0} f' observability/alerts.md)"
  _declared="$(grep -oE '^[[:space:]]*-[[:space:]]*name:[[:space:]]*[a-zA-Z_][a-zA-Z0-9_]*' observability/emitted-metrics.yaml | awk '{print $NF}' | sort -u)"
  if [[ -n "$_gray" ]]; then
    # Identifiers inside the fenced expression only -- prose names series too,
    # and counting those would let a paragraph satisfy the row.
    #
    # AND NOT FUNCTION NAMES. Measured while writing this: without the
    # trailing-paren filter, `min_over_time` and `avg_over_time` counted as
    # "series this service does not emit", so the row PASSED on an expression
    # whose every actual series was self-emitted -- the exact substitution it
    # exists to catch, certified green by two PromQL builtins.
    #
    # AND NOT COMMENTS INSIDE THE FENCE, for the same reason and found the same
    # way: with the `#` lines left in, swapping the live client series for a
    # self-emitted one still PASSED, because the comment ABOVE it still named
    # the external series it no longer used. A mention is not a citation.
    while read -r _m; do
      [[ -n "$_m" ]] || continue
      [[ "$_m" == *"(" ]] && continue          # a call, not a series
      grep -qxF "$_m" <<<"$_declared" || _external=$((_external+1))
    done < <(awk '/^```/{f=!f;next} f' <<<"$_gray" | sed 's/#.*$//' \
             | grep -oE '\b[a-z][a-z0-9]*_[a-z0-9_]+\b\(?' | sort -u)
  fi
  if [[ -n "$_gray" && $_external -gt 0 ]]; then
    row "differential-observability" PASS "gray-failure alert present and citing $_external series this service does not emit (the client vantage)"
  elif [[ -n "$_gray" ]]; then
    row "differential-observability" FAIL "the gray-failure alert cites ONLY series this service emits -- a self-reported client view executes in the same process and goes quiet in exactly the failure the alert exists for"
  elif waived gray-failure-no-external-vantage; then
    row "differential-observability" NA "live waiver with owner+expiry in registries/waivers.yaml"
  else
    row "differential-observability" FAIL "no alert on the DISAGREEMENT between a client vantage and self-reported readiness, and no live waiver (Huang et al., HotOS 2017: the detectable quantity is the gap, not either view)"
  fi
}
differential_observability_row

# --- report --------------------------------------------------------------
# --- SILENCE IS NOT A VERDICT -----------------------------------------------
#
# A row that is never emitted counts in neither PASS, FAIL nor NA: it evaporates
# from the report AND from the tally, and the run still ends COMPLETE. That is
# the quietest failure this file can have -- worse than a red row, because
# nothing draws the eye to it.
#
# It is reachable through ordinary conditionals. Measured on a repo without a
# docs/RUNBOOK.md, `runbook-citations-resolve` simply does not appear; on a repo
# whose tests carry no `//go:build` integration tag, `ci-runs-integration-lane`
# does not appear even when the lane exists; and every §14/§15 security row sits
# inside `if [[ -d $wf ]]`, so a repo with no .github/workflows loses four rows
# without a single FAIL.
#
# So: the dimension names this script CAN emit are derived from its own source,
# and any one that produced no row becomes FAIL "not probed". Derived rather
# than hand-listed so it cannot drift out of date -- a hand-maintained list is
# one more thing that silently stops matching.
#
# Rows whose name is built from a variable are invisible to this derivation and
# are simply extra; the guard is one-directional on purpose.
# Matched ANYWHERE on the line, not anchored to its start.
#
# The first version anchored at `^[[:space:]]*(el)?(se)?[[:space:]]*row "` and
# was blind to part of the declared rows, because this file's dominant idiom for
# one-liners puts `row` mid-line after `&&` or `||`.
#
# NUMBERS RE-MEASURED AT THE RECONCILIATION MERGE (2026-08-26), not carried
# over. They had gone stale in the ordinary way: the merge was clean, so nothing
# forced anyone to look at them. As written here they said "9 of the 55"; both
# halves had moved. Measured on the merged tree:
#
#   total declared rows (unanchored)  56   was 55 -- the sigpipe branch added
#                                          probe-self:no-pipe-into-grep-q
#   seen by the anchored form         50
#   blind set                          6   was 9
#
# RE-MEASURED AGAIN AT THE WIRING-ROWS LANDING (2026-08-27), and they had gone
# stale in exactly the way this comment predicts -- the reader who trusted "56"
# would have been three rows out before this change added two more:
#
#   total declared rows (unanchored)  61   was 56 as written above
#   seen by the anchored form         55
#   blind set                          6   the same six, listed below
#
# The blind set is unchanged in MEMBERSHIP, which is the point worth recording:
# both rows landed here (crash-only-state-identity, differential-observability)
# start their line, so they are seen by either form and the argument below is
# untouched by them.
#
#   advisory-lane, auto-recovery:self_recovery, cheap-gate, nightly-trends,
#   registries, secret-scan-all-triggers
#
# The three that LEFT the blind set -- changed-line-coverage,
# ci-runs-integration-lane and sbom -- were rewritten from one-liners into
# multi-line forms by branches merged alongside this one, so they now start
# their line. That is an argument for the unanchored form getting STRONGER, not
# weaker: the blind set is a property of whichever idiom is in use on a given
# day, which is exactly why the derivation must not depend on it.
#
# `registries`/`secret-scan-all-triggers` remain two of the §14/§15 rows the
# sentence below names. A guard blind to its own worked examples is worse than
# no guard: it reads as covering them.
#
# Caught by a reviewer, not by me, and the lesson is the one this file keeps
# relearning -- an anchor that fits the shape you happened to look at.
# (declared_literal_rows is that grep, defined once near the top so the sharding
# derivation can check itself against exactly this set.)
declared_rows=$(declared_literal_rows); declared_all="$declared_rows"
# 50, not 20: the real count is 61 (re-measured 2026-08-27 at the wiring-rows
# landing; 56 at the 2026-08-26 reconciliation merge, 55 when this line was
# written), and a floor low enough to be met by a half-broken matcher is a floor
# that would have accepted the 46 above.
#
# THE FLOOR ITSELF IS DELIBERATELY NOT RAISED TO 61. It is not a row census --
# a floor that tracks the count has to be edited on every added row, which is
# the shape of a number that gets edited without being thought about. It fences
# the derivation COLLAPSING, and 50 still does that.
#
# WHAT THIS FLOOR DOES NOT CATCH, said plainly so nobody reads more into it than
# is there: it does NOT catch a regression to the anchored matcher. That form
# derives 55 on this tree (50 before the wiring-rows landing), and neither is
# < 50, so it would pass clean.
# The floor catches a derivation that COLLAPSES -- an empty or near-empty list,
# which is the fail-open shape it was written for -- and nothing finer. Raising
# it to bracket the anchored form would turn it into a number that has to be
# edited every time a row is added, i.e. a number that gets edited without being
# thought about, and it would still only fence one known-bad matcher. The real
# guard against that regression is the comment above plus review, and stating
# the limit here is preferable to a floor that looks stronger than it is.
if (( $(grep -c . <<<"$declared_rows") < 50 )); then
  # The derivation itself must not fail open. If it stops matching, this guard
  # would silently protect nothing -- exactly the shape it exists to catch.
  [[ -z "$SHARD_GROUP" ]] || ROW_KEYS+=("$SHARD_U 2 0"); ROWS+=("row-derivation|FAIL|could not derive the declared dimension list from this script -- the not-probed guard is inert")
  fails=$((fails+1))
else
  # In a shard, only the literal ids this group OWNS are owed a row here; every
  # other group's are owed by that group's shard, and the merge checks each
  # declared id (variable-named ones included) is accounted for exactly once.
  if [[ -n "$SHARD_GROUP" ]]; then
    declared_rows=$(awk -F'\t' -v g="$SHARD_GROUP" '$2 == g && $3 == "literal" { print $1 }' <<<"$SHARD_OWNERS_TSV" | sort -u)
  fi
  emitted_rows=$(printf '%s\n' ${ROWS[@]+"${ROWS[@]}"} | cut -d'|' -f1 | sort -u)
  while IFS= read -r d; do
    [[ -n "$d" ]] || continue
    grep -qxF "$d" <<<"$emitted_rows" && continue
    # (key: the id's position in the FULL run's sorted list, so the merge
    # interleaves the groups' not-probed rows exactly as a full run lists them)
    [[ -z "$SHARD_GROUP" ]] || ROW_KEYS+=("$SHARD_U 2 $(grep -nxF -- "$d" <<<"$declared_all" | cut -d: -f1)")
    ROWS+=("$d|FAIL|not probed: no branch emitted this dimension, and an unemitted row counts in neither PASS, FAIL nor NA")
    fails=$((fails+1))
  done <<<"$declared_rows"
fi

if [[ -n "$SHARD_GROUP" ]]; then
  # A SHARD: print the usual table for this group's rows, write the
  # machine-readable results file the aggregator consumes, and exit. No evidence
  # record -- that is the aggregator's to write, once, for the whole commit.
  shard_print_table
  shard_write_results || exit 1
  (( fails == 0 )) || { echo "GROUP $SHARD_GROUP: INCOMPLETE -- $fails probe(s) failed."; exit 1; }
  echo "GROUP $SHARD_GROUP: COMPLETE -- results written; the aggregator (--merge) decides the verdict."
  exit 0
fi
shard_print_table
shard_write_record
shard_verdict
