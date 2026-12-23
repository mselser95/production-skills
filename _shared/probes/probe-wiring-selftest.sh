#!/usr/bin/env bash
# probe-wiring-selftest.sh — the verifier of probe-wiring.sh.
#
# Every case below is a state this repo actually reached on 2026-08-29, not an
# imagined one. Two of them are regressions caught by review AFTER the probe was
# written and mutation-tested by hand, which is the argument for this file
# existing at all: hand-mutation proves a gate once, on the day someone
# remembers. Cases 3 and 4 are the ones a reading would never have produced.
#
# Fixtures are built OUTSIDE this repository on purpose. probe-wiring resolves
# its root with `git rev-parse --show-toplevel`, so a fixture built inside the
# working tree would make the probe walk the real repo and every case would
# measure production instead of the fixture.
set -uo pipefail

PROBE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/probe-wiring.sh"
[[ -r "$PROBE" ]] || { echo "selftest: cannot read $PROBE" >&2; exit 2; }

ok=0; failed=0
work="$(mktemp -d)" || exit 2
trap 'rm -rf "$work"' EXIT

# litrep <file> <old> <new>: the file with the FIRST occurrence of the literal <old> replaced by <new>, on stdout. Replaces the bash
# `${content/'old'/'new'}`: a quoted pattern aborts on bash 3.2, and on a 100 KB probe it never returns there. ENVIRON, not -v, so no
# backslash is interpreted.
litrep() { LR_OLD="$2" LR_NEW="$3" awk 'BEGIN { o = ENVIRON["LR_OLD"]; n = ENVIRON["LR_NEW"] } !done && (i = index($0, o)) { $0 = substr($0, 1, i - 1) n substr($0, i + length(o)); done = 1 } { print }' "$1"; }

# Build a fixture repo: a Makefile invoking the probes named in $@, plus a
# probe file for each name given after the '--'.
fixture() {
  local dir="$work/$1"; shift
  local -a invoked=() present=()
  local seen_sep=0
  for a in "$@"; do
    if [[ "$a" == "--" ]]; then seen_sep=1; continue; fi
    if (( seen_sep )); then present+=("$a"); else invoked+=("$a"); fi
  done
  rm -rf "$dir"; mkdir -p "$dir/_shared/probes"
  { echo "PROBES := _shared/probes"
    echo "gates:"
    for i in ${invoked[@]+"${invoked[@]}"}; do echo -e "\t@bash \$(PROBES)/$i"; done
  } > "$dir/Makefile"
  for p in ${present[@]+"${present[@]}"}; do printf '#!/usr/bin/env bash\necho stub\n' > "$dir/_shared/probes/$p"; done
  # the declared exceptions must exist or the probe exits 2 by design
  for e in verify-standard.sh prove-mutation.sh acceptance-coverage.sh acceptance-gap.sh gate-run.sh brand-strings.sh skill-sql-live.sh write-mask-check.sh; do
    printf '#!/usr/bin/env bash\necho stub\n' > "$dir/_shared/probes/$e"
  done
  echo "$dir"
}

check() { # name expected-rc dir [extra-grep]
  local name="$1" want="$2" dir="$3" needle="${4:-}"
  local out rc
  out=$( cd "$dir" && bash "$PROBE" 2>&1 ); rc=$?
  local why=""
  (( rc == want )) || why="rc=$rc want=$want"
  if [[ -z "$why" && -n "$needle" ]] && ! grep -qF "$needle" <<<"$out"; then
    why="output did not mention '$needle'"
  fi
  if [[ -z "$why" ]]; then
    printf '  ok    %-58s\n' "$name"; ok=$((ok+1))
  else
    printf '  FAIL  %-58s %s\n' "$name" "$why"; printf '%s\n' "$out" | sed 's/^/          /'; failed=$((failed+1))
  fi
}

echo "probe-wiring selftest"

# 1. GREEN BASELINE. Without it every case below could "pass" because the probe
#    fails on everything, which is the classic selftest that proves nothing.
d=$(fixture green a.sh b.sh -- a.sh b.sh)
check "all probes wired -> 0" 0 "$d"

# 2. An orphan is found and NAMED. A count alone cannot be acted on.
d=$(fixture orphan a.sh -- a.sh b.sh)
check "an unwired probe -> 1, named" 1 "$d" "orphaned: _shared/probes/b.sh"

# 3. THE SUBSTRING REGRESSION, found by review on 2026-08-29. `grep -F` on the
#    bare basename reported `wiring.sh` as wired because the Makefile contained
#    `probe-wiring.sh`. An unwired gate reported as covered is strictly worse
#    than an absent one.
d=$(fixture substring probe-wiring.sh -- probe-wiring.sh wiring.sh)
check "orphan whose name is a substring of a wired one -> 1" 1 "$d" "orphaned: _shared/probes/wiring.sh"

# 4. And the other direction of the same fix: a genuinely wired probe must still
#    be recognised through \$(PROBES)/ and through a plain bash invocation. A
#    delimiter fix that over-tightens turns every probe into an orphan.
d=$(fixture stillwired probe-wiring.sh -- probe-wiring.sh)
check "a wired probe reached via \$(PROBES)/ -> 0" 0 "$d"

# 5. COMMENTS ARE NOT INVOCATIONS. The defect this repo has now recorded six
#    times: a presence check satisfied by prose.
d=$(fixture commented a.sh -- a.sh b.sh)
printf '# b.sh runs elsewhere: $(PROBES)/b.sh\n' >> "$d/Makefile"
check "probe named only in a comment -> 1" 1 "$d" "orphaned: _shared/probes/b.sh"

# 6. A STALE EXCEPTION IS AN ERROR, not a silent excuse. The declared exception
#    names verify-standard.sh; remove it and the list is excusing something that
#    no longer exists.
d=$(fixture staleexc a.sh -- a.sh)
rm -f "$d/_shared/probes/verify-standard.sh"
check "exception naming a missing probe -> 2" 2 "$d" "does not exist"

# 7. ZERO PROBES is a refusal. "All zero probes are wired" is true and useless.
d=$(fixture noprobes a.sh --)
rm -f "$d/_shared/probes/verify-standard.sh" "$d/_shared/probes/prove-mutation.sh" "$d/_shared/probes/acceptance-coverage.sh" "$d/_shared/probes/acceptance-gap.sh" "$d/_shared/probes/gate-run.sh" "$d/_shared/probes/brand-strings.sh" "$d/_shared/probes/skill-sql-live.sh" "$d/_shared/probes/write-mask-check.sh"
check "zero probes -> 2, not 0" 2 "$d" "ZERO probes"

# 8. ZERO SURFACES is a refusal too. With no Makefile, no workflow and no hook,
#    every probe would be reported orphaned -- a result that measures the
#    fixture, not the repo.
d=$(fixture nosurfaces a.sh -- a.sh)
rm -f "$d/Makefile"
check "zero invoker surfaces -> 2, not a wall of orphans" 2 "$d" "ZERO invoker surfaces"

# 9. A GLOB IS AN INVOCATION. `make selftests` runs $(PROBES)/*-selftest.sh
#    deliberately, so that a selftest added tomorrow cannot be omitted from a
#    hand-kept list. A literal-only matcher called every one of those an orphan
#    -- measured 2026-08-29, when this probe reported its own new selftest
#    unwired while make was running it. False orphans are the expensive
#    direction: a gate that cries wolf gets deleted, not fixed.
d=$(fixture globbed 'a.sh' -- a.sh x-selftest.sh)
printf '\t@for t in $(PROBES)/*-selftest.sh; do bash "$$t"; done\n' >> "$d/Makefile"
check "probe covered by a *-selftest.sh glob -> 0" 0 "$d"

# 10. AND THE GLOB MUST NOT BECOME A RUBBER STAMP. A probe the glob does not
#     match is still an orphan; if this case ever passes as 0, the glob logic
#     has widened into an excuse for everything.
d=$(fixture globbed_narrow 'a.sh' -- a.sh x-selftest.sh unrelated.sh)
printf '\t@for t in $(PROBES)/*-selftest.sh; do bash "$$t"; done\n' >> "$d/Makefile"
check "glob does not excuse a non-matching orphan -> 1" 1 "$d" "orphaned: _shared/probes/unrelated.sh"

# 11. A BARE *.sh MUST NOT EXCUSE EVERYTHING. The literal-character floor exists
#     so that one sloppy glob in a workflow cannot silently retire this gate.
d=$(fixture globbed_bare 'a.sh' -- a.sh lonely.sh)
printf '\t@echo $(PROBES)/*.sh\n' >> "$d/Makefile"
check "a bare *.sh does not excuse an orphan -> 1" 1 "$d" "orphaned: _shared/probes/lonely.sh"

# 12. AN EXCEPTION BELONGS TO A DIRECTORY, and forgetting that made the tool
#     refuse an argument it advertises. Found by review on 2026-08-29: the
#     declared exception was keyed by BASENAME, so `probe-wiring.sh scripts`
#     exited 2 complaining that verify-standard.sh "does not exist in scripts/"
#     -- true, and not a finding, because that excuse was never about scripts/.
#     Keys are paths now, and an exception for another tree is out of scope
#     rather than stale.
d=$(fixture otherdir a.sh -- a.sh)
mkdir -p "$d/tools"
printf '#!/usr/bin/env bash\necho stub\n' > "$d/tools/tool.sh"
printf '\t@bash tools/tool.sh\n' >> "$d/Makefile"
out=$( cd "$d" && bash "$PROBE" tools 2>&1 ); rc=$?
if (( rc == 0 )) && ! grep -qF "verify-standard.sh" <<<"$out"; then
  printf '  ok    %-58s\n' "scanning another dir: out-of-scope exception ignored"; ok=$((ok+1))
else
  printf '  FAIL  %-58s rc=%s\n' "scanning another dir: out-of-scope exception ignored" "$rc"
  printf '%s\n' "$out" | sed 's/^/          /'; failed=$((failed+1))
fi

echo
# 12. A BACKTICK IN AN EXCEPTION REASON IS A COMMAND. Found 2026-10-02: one
#     reason read (`make acceptance`, ...) inside double quotes, so loading the
#     probe RAN make in the caller's cwd. The source is checked, so the case
#     mutates a copy of the probe itself.
d=$(fixture backtick a.sh -- a.sh)
mut="$d/probe-wiring.sh"; sed 's/^: exc-end/exc _shared\/probes\/zz.sh "runs `true` here"\n&/' "$PROBE" > "$mut"
out=$( cd "$d" && bash "$mut" 2>&1 ); rc=$?
if (( rc == 2 )) && grep -qF 'contains a backtick' <<<"$out"; then printf '  ok    %-58s\n' "backtick in an exception reason -> 2"; ok=$((ok+1))
echo "MUTATION-RED: backtick exception reason injected"
else printf '  FAIL  %-58s rc=%s\n' "backtick in an exception reason -> 2" "$rc"; printf '%s\n' "$out" | sed 's/^/          /' | head -5; failed=$((failed+1)); fi

# 13. A VALID EXCEPTION MUST NOT BE READ AS STALE WHEN THE PROBE LIST IS LONG.
#     Found 2026-11-27: the pre-commit hook failed twice with "declared exception
#     'prod-new/template/scripts/kill-durability.sh' names a probe that does not
#     exist" while the file was on disk. The check was
#       printf '%s\n' "${PROBES[@]}" | grep -qxF -- "$e"
#     under pipefail: grep -q exits on its first hit, printf is still writing,
#     takes SIGPIPE (141), and pipefail turned the MATCH into "not found". It
#     depends on who wins a scheduling race, so it was rare when idle and common
#     under load -- which is why it passed alone. A fixture cannot control the
#     scheduler, so it controls the other variable: a list far larger than the
#     pipe buffer with the match at the TOP, which makes the old code lose the
#     race every time (measured: 50/50 iterations false-FAIL on the old code).
#     The exception loop is LIFTED from the probe by anchor, not copied, so a
#     regression in the probe is a regression here; running the whole probe 50
#     times would cost minutes of forks for the same pipeline.
lift=$(awk '!on && (/^probe_lines=/ || /^for e in \$\{EXC_KEYS\[@\]\+/) {on=1} on {print} on && /^done/ {exit}' "$PROBE")
big=()
for ((i = 0; i < 1500; i++)); do printf -v pad '%0200d' "$i"; big+=("_shared/probes/zz-$pad-selftest.sh"); done
iters=50; bad_iters=0; first_bad=""
for ((i = 0; i < iters; i++)); do
  # EXC_KEYS, PROBE_DIR and PROBES are read by the lifted code in the eval
  # shellcheck disable=SC2034
  out=$( (
    set -uo pipefail
    EXC_KEYS=(_shared/probes/aa-valid-exception.sh); EXC_VALS=(declared)
    PROBE_DIR=_shared/probes
    PROBES=(_shared/probes/aa-valid-exception.sh ${big[@]+"${big[@]}"})
    eval "$lift"
    echo reached
  ) 2>&1 ); rc=$?
  if (( rc != 0 )) || [[ "$out" != reached ]]; then bad_iters=$((bad_iters + 1)); first_bad=${first_bad:-"rc=$rc: ${out:0:80}"}; fi
done
if [[ -n "$lift" ]] && (( bad_iters == 0 )); then
  printf '  ok    %-58s\n' "valid exception, 1500-probe list, $iters x -> never stale"; ok=$((ok+1))
else
  printf '  FAIL  %-58s %s/%s bad (lifted %s lines) %s\n' "valid exception read as stale on a long list" "$bad_iters" "$iters" "$(wc -l <<<"$lift" | tr -d ' ')" "$first_bad"; failed=$((failed+1))
fi

# 20. THE RUNNER AS AN INVOKER SURFACE (scripts/evidence-record.sh owns GATES and the suite list; the
#     Makefile only calls it). provenance: candidate; ttl: 2027-02-27; pinning: true
#     rfix <name> <makefile recipe line> <runner body> : a fixture whose only probe, r.sh, is named
#     (or not) by a scratch runner, with the Makefile calling it (or not).
rfix() {
  local d; d=$(fixture "$1" -- r.sh)
  mkdir -p "$d/scripts"
  printf 'PROBES := _shared/probes\ngates:\n%b\n' "$2" > "$d/Makefile"
  printf '#!/usr/bin/env bash\n%b\n' "$3" > "$d/scripts/evidence-record.sh"
  echo "$d"
}
GATES_R='GATES=(\n  "g-r|bash _shared/probes/r.sh"\n)\nPRE_IDS=()\nPOST_IDS=()\nAGG_IDS=()'
CALL='\t@bash scripts/evidence-record.sh --run gates'
d=$(rfix rn-ok "$CALL" "$GATES_R")
check "runner: r.sh in GATES, the Makefile drives the runner -> 0" 0 "$d"
d=$(rfix rn-nodrive '\t@true' "$GATES_R")
check "runner: r.sh in GATES but the Makefile does not call the runner -> orphan" 1 "$d" "orphaned: _shared/probes/r.sh"
d=$(rfix rn-comment "$CALL" '# r.sh: bash _shared/probes/r.sh\nGATES=(\n  # "g-r|bash _shared/probes/r.sh"\n)\nPRE_IDS=()\nPOST_IDS=()\nAGG_IDS=()')
check "runner: r.sh named only in comments of the runner -> orphan" 1 "$d" "orphaned: _shared/probes/r.sh"
d=$(rfix rn-removed "$CALL" 'GATES=(\n  "g-x|bash _shared/probes/x.sh"\n)\nPRE_IDS=()\nPOST_IDS=()\nAGG_IDS=()')
check "runner: r.sh removed from GATES -> orphan" 1 "$d" "orphaned: _shared/probes/r.sh"
d=$(rfix rn-string "$CALL" 'NOTE="bash _shared/probes/r.sh"\nGATES=(\n)\nPRE_IDS=()\nPOST_IDS=()\nAGG_IDS=()')
check "runner: r.sh named in a string that is not a GATES entry -> orphan" 1 "$d" "orphaned: _shared/probes/r.sh"
d=$(rfix rn-post "$CALL" 'GATES=(\n  "g-r|bash _shared/probes/r.sh"\n)\nPRE_IDS=()\nPOST_IDS=(g-r)\nAGG_IDS=()')
check "runner: a post-group gate is NOT driven by --run gates -> orphan" 1 "$d" "orphaned: _shared/probes/r.sh"
d=$(rfix rn-attest '\t@bash scripts/evidence-record.sh --attest' 'GATES=(\n  "g-r|bash _shared/probes/r.sh"\n)\nPRE_IDS=()\nPOST_IDS=(g-r)\nAGG_IDS=()')
check "runner: --attest drives every GATES entry, a post gate included -> 0" 0 "$d"
d=$(rfix rn-id '\t@bash scripts/evidence-record.sh --run g-r' 'GATES=(\n  "g-r|bash _shared/probes/r.sh"\n)\nPRE_IDS=()\nPOST_IDS=(g-r)\nAGG_IDS=()')
check "runner: --run <id> drives that gate -> 0" 0 "$d"
d=$(rfix rn-mkcomment '# bash scripts/evidence-record.sh --run gates' "$GATES_R")
check "runner: a Makefile COMMENT calling the runner drives nothing -> orphan" 1 "$d" "orphaned: _shared/probes/r.sh"

d=$(fixture rn-helper -- a.sh); mkdir -p "$d/scripts"
# the real scripts/ exceptions are in scope when scripts is scanned, so each must resolve in the fixture
for s in train train-gates mutation-noop-shim suite-inputs-confirm mutred-record mutation-evidence-readiness; do printf '#!/usr/bin/env bash\necho stub\n' > "$d/scripts/$s.sh"; done
printf 'PROBES := _shared/probes\ngates:\n\t@bash $(PROBES)/a.sh\n\t@bash scripts/evidence-record.sh --run gates\n' > "$d/Makefile"
printf '#!/usr/bin/env bash\necho stub\n' > "$d/scripts/h.sh"
printf 'GATES=(\n)\nPRE_IDS=()\nPOST_IDS=()\nAGG_IDS=()\nRUNNER_HELPERS=(\n  scripts/h.sh\n)\n' > "$d/scripts/evidence-record.sh"
out=$( cd "$d" && bash "$PROBE" scripts 2>&1 ); rc=$?
if (( rc == 0 )); then printf '  ok    %-58s\n' "runner: a RUNNER_HELPERS script is wired while the runner is driven"; ok=$((ok+1)); else printf '  FAIL  %-58s rc=%s\n' "runner helper" "$rc"; failed=$((failed+1)); fi
printf 'GATES=(\n)\nPRE_IDS=()\nPOST_IDS=()\nAGG_IDS=()\nRUNNER_HELPERS=(\n)\n' > "$d/scripts/evidence-record.sh"
out=$( cd "$d" && bash "$PROBE" scripts 2>&1 ); rc=$?
if (( rc == 1 )) && grep -qF "orphaned: scripts/h.sh" <<<"$out"; then printf '  ok    %-58s\n' "runner: a script not in RUNNER_HELPERS is an orphan"; ok=$((ok+1)); else printf '  FAIL  %-58s rc=%s\n' "runner helper absent" "$rc"; failed=$((failed+1)); fi

# 14. A FILE SOURCED BY A DRIVEN SUITE IS DRIVEN (2026-12-03: a suite split in parts that share one sourced fixture).
#     The wrapper b-selftest.sh is driven by the *-selftest.sh glob; it sources lib/fixture.sh through a dirname form.
#     A lib file sourced by nothing stays an orphan, and so does one sourced only by an orphan.
d=$(fixture sourced 'a.sh' -- a.sh b-selftest.sh)
printf '\t@for t in $(PROBES)/*-selftest.sh; do bash "$$t"; done\n' >> "$d/Makefile"
mkdir -p "$d/_shared/probes/lib"
printf '#!/usr/bin/env bash\necho lib\n' > "$d/_shared/probes/lib/fixture.sh"
printf '#!/usr/bin/env bash\n. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/fixture.sh"\n' > "$d/_shared/probes/b-selftest.sh"
check "a lib sourced by a driven suite is driven -> 0" 0 "$d"
mut="$d/probe-wiring.sh"; sed 's/(source|\\\.)/(NOSOURCERULE)/' "$PROBE" > "$mut"
if cmp -s "$mut" "$PROBE"; then printf '  FAIL  %-58s\n' "mutant: the sourced-counts rule dropped (edit changed nothing)"; failed=$((failed+1))
else
  out=$( cd "$d" && bash "$mut" 2>&1 ); rc=$?
  if (( rc == 1 )) && grep -qF "orphaned: _shared/probes/lib/fixture.sh" <<<"$out"; then printf '  ok    %-58s\n' "mutant: the sourced-counts rule dropped -> RED (control GREEN)"; ok=$((ok+1))
  echo "MUTATION-RED: the sourced-counts rule dropped"
  else printf '  FAIL  %-58s rc=%s\n' "mutant: the sourced-counts rule dropped -> RED" "$rc"; failed=$((failed+1)); fi
fi
d=$(fixture sourced_none 'a.sh' -- a.sh b-selftest.sh)
printf '\t@for t in $(PROBES)/*-selftest.sh; do bash "$$t"; done\n' >> "$d/Makefile"
mkdir -p "$d/_shared/probes/lib"
printf '#!/usr/bin/env bash\necho lib\n' > "$d/_shared/probes/lib/fixture.sh"
check "a lib sourced by nothing stays an orphan -> 1" 1 "$d" "orphaned: _shared/probes/lib/fixture.sh"
printf '#!/usr/bin/env bash\n# . lib/fixture.sh\necho "lib/fixture.sh"\n' > "$d/_shared/probes/b-selftest.sh"
check "a lib named only in a comment or a string of a suite -> 1" 1 "$d" "orphaned: _shared/probes/lib/fixture.sh"
d=$(fixture sourced_orphan 'a.sh' -- a.sh orphan.sh)
mkdir -p "$d/_shared/probes/lib"
printf '#!/usr/bin/env bash\necho lib\n' > "$d/_shared/probes/lib/fixture.sh"
printf '#!/usr/bin/env bash\n. lib/fixture.sh\n' > "$d/_shared/probes/orphan.sh"
check "a lib sourced only by an orphan stays an orphan -> 1" 1 "$d" "orphaned: _shared/probes/lib/fixture.sh"

# 15. THE SOURCED PATH IS RESOLVED, NOT MATCHED BY BASENAME, AND ONLY EXECUTED TEXT COUNTS. A driven suite sources
#     lib/x.sh; a genuine orphan other/x.sh shares the basename and must stay orphaned. A dangling source line, a
#     `source` inside a heredoc body or inside a multi-line string, and a $VAR the file never assigns drive nothing.
srcfix() { # <name> <body of b-selftest.sh>: lib/x.sh and other/x.sh present, b-selftest.sh driven by the glob
  local dd; dd=$(fixture "$1" 'a.sh' -- a.sh b-selftest.sh)
  printf '\t@for t in $(PROBES)/*-selftest.sh; do bash "$$t"; done\n' >> "$dd/Makefile"
  mkdir -p "$dd/_shared/probes/lib" "$dd/_shared/probes/other"
  printf '#!/usr/bin/env bash\necho lib\n' > "$dd/_shared/probes/lib/x.sh"
  printf '#!/usr/bin/env bash\necho other\n' > "$dd/_shared/probes/other/x.sh"
  printf '#!/usr/bin/env bash\n%s\n' "$2" > "$dd/_shared/probes/b-selftest.sh"
  echo "$dd"
}
libdriven() { # <name> <dir>: lib/x.sh is NOT reported orphaned
  local out; out=$( cd "$2" && bash "$PROBE" 2>&1 )
  if grep -qF "orphaned: _shared/probes/lib/x.sh" <<<"$out"; then printf '  FAIL  %-58s\n' "$1"; failed=$((failed+1)); else printf '  ok    %-58s\n' "$1"; ok=$((ok+1)); fi
}
d=$(srcfix collide '. "$(dirname "${BASH_SOURCE[0]}")/lib/x.sh"')
check "basename collision: other/x.sh stays an orphan -> 1" 1 "$d" "orphaned: _shared/probes/other/x.sh"
libdriven "basename collision: the really sourced lib/x.sh is driven" "$d"
d=$(srcfix dangling 'source "${BASH_SOURCE%/*}/lib/nothere.sh"')
check "a dangling source line drives nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix hd_source $'cat <<EOF\nsource lib/x.sh\nEOF\ncat <<-\'EOT\'\n\t. lib/x.sh\n\tEOT')
check "source / . inside heredoc bodies drive nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix hd_dot $'cat <<"EOF"\n. lib/x.sh\nEOF')
check ". inside a quoted-delimiter heredoc drives nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix mlstring $'msg="first line\nsource lib/x.sh\nlast"')
check "source inside a multi-line string drives nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix hd_after $'cat <<EOF\nnot code\nEOF\nsource "${BASH_SOURCE%/*}/lib/x.sh"')
libdriven "a real source line after a heredoc is driven (control)" "$d"
d=$(srcfix herevar $'HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"\n. "$HERE/lib/x.sh"')
libdriven "\$HERE assigned in the file resolves -> driven" "$d"
d=$(srcfix hereunset '. "$HERE/lib/x.sh"')
check "a \$VAR the file never assigns drives nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
# 16. THREE FORMS THAT DO NOT NAME THE LOADED FILE. In a sourced file $0 is the TOP script; a plain relative path is
#     resolved against the CWD; `..` folded lexically is wrong under a symlink. Each drives nothing.
d=$(srcfix dollar0 '. "${BASH_SOURCE%/*}/lib/x.sh"')
printf '#!/usr/bin/env bash\n. "$(dirname "$0")/y.sh"\n' > "$d/_shared/probes/lib/x.sh"
printf '#!/usr/bin/env bash\necho y\n' > "$d/_shared/probes/lib/y.sh"
check "\$0 inside a sourced lib drives nothing (lib/y.sh stays orphan) -> 1" 1 "$d" "orphaned: _shared/probes/lib/y.sh"
d=$(srcfix plainrel 'source lib/x.sh')
check "a plain relative source (CWD-relative) drives nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix dotdot '. "${BASH_SOURCE%/*}/other/../lib/x.sh"')
check "a path containing .. drives nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix dollar0top '. "$(dirname "$0")/lib/x.sh"')
check "a \$0 form in a suite drives nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"

# 17. A CHILD BASH THAT RUNS A BASH_SOURCE-RESOLVED FILE DRIVES IT TOO (a wrapper that `exec bash`es its fixture so $0 stays
#     the fixture's own). Same strictness as `source`: a bare `bash x`, a `bash -x`, a $0 form and a `bash` that only
#     appears in a heredoc or a comment drive nothing. Mutant: the child-bash rule dropped -> the exec form goes RED.
d=$(srcfix bashexec 'ITRAIN_PART="a" exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/x.sh" "$@"')
libdriven "ITRAIN_PART=a exec bash \"\$(cd dirname BASH_SOURCE)/lib/x.sh\" -> driven" "$d"
d=$(srcfix bashplain 'bash "$(dirname "${BASH_SOURCE[0]}")/lib/x.sh"')
libdriven "bash \"\$(dirname BASH_SOURCE)/x\" without exec -> driven" "$d"
d=$(srcfix bashbare 'bash lib/x.sh')
check "a bare bash lib/x.sh drives nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix bashflag 'exec bash -x "${BASH_SOURCE%/*}/lib/x.sh"')
check "bash -x <path> drives nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix bashdollar0 'exec bash "$(dirname "$0")/lib/x.sh"')
check "exec bash with a \$0 form drives nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix bashother 'exec bash "${BASH_SOURCE%/*}/other/x.sh"')
check "exec bash of other/x.sh leaves lib/x.sh an orphan -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix bashheredoc $'cat <<EOF\nexec bash "${BASH_SOURCE%/*}/lib/x.sh"\nEOF')
check "exec bash inside a heredoc body drives nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix bashcomment '# exec bash "${BASH_SOURCE%/*}/lib/x.sh"')
check "exec bash in a comment drives nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix bashnotfirst 'echo bash "${BASH_SOURCE%/*}/lib/x.sh"')
check "bash that is not the first word (echo bash ...) drives nothing -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
mut="$d/probe-wiring.sh"; sed 's/(exec\[ \\t\]+)?bash/(exec[ \\t]+|echo[ \\t]+)?bash/' "$PROBE" > "$mut"
if cmp -s "$mut" "$PROBE"; then printf '  FAIL  %-58s\n' "mutant: echo skipped like a NAME=value prefix (edit changed nothing)"; failed=$((failed+1))
else
  out2=$( cd "$d" && bash "$mut" 2>&1 )
  # p693 guard: the mutant must parse and must show its EXACT degraded outcome (lib/x.sh driven, the control orphan other/x.sh still reported); a crashing mutant prints neither.
  if ! { bash -n "$mut" && grep -qF "orphaned: _shared/probes/other/x.sh" <<<"$out2"; }; then printf '  FAIL  %-58s\n' "mutant: echo skipped before bash -> does not parse or crashed (guard), not counted as caught"; echo "$ok ok, $((failed+1)) failed"; exit 1; fi
  if ! grep -qF "orphaned: _shared/probes/lib/x.sh" <<<"$out2"; then printf '  ok    %-58s\n' "mutant: echo skipped before bash -> x driven, RED (control orphan)"; ok=$((ok+1))
  echo "MUTATION-RED: echo skipped before bash"
  else printf '  FAIL  %-58s\n' "mutant: echo skipped before bash -> RED" ; failed=$((failed+1)); fi
fi
d=$(srcfix bashmut 'ITRAIN_PART="a" exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/x.sh" "$@"')
mut="$d/probe-wiring.sh"; sed 's/(exec\[ \\t\]+)?bash/(NOBASHRULE)?bash/' "$PROBE" > "$mut"
if cmp -s "$mut" "$PROBE"; then printf '  FAIL  %-58s\n' "mutant: the child-bash rule dropped (edit changed nothing)"; failed=$((failed+1))
else
  out=$( cd "$d" && bash "$PROBE" 2>&1 )
  out2=$( cd "$d" && bash "$mut" 2>&1 ); rc=$?
  if ! grep -qF "orphaned: _shared/probes/lib/x.sh" <<<"$out" && (( rc == 1 )) && grep -qF "orphaned: _shared/probes/lib/x.sh" <<<"$out2"; then printf '  ok    %-58s\n' "mutant: the child-bash rule dropped -> RED (control GREEN)"; ok=$((ok+1))
  echo "MUTATION-RED: the child-bash rule dropped"
  else printf '  FAIL  %-58s rc=%s\n' "mutant: the child-bash rule dropped -> RED" "$rc"; failed=$((failed+1)); fi
fi

# 18. BACKSLASH CONTINUATIONS ARE ONE LOGICAL LINE. `echo x \` over a bash/source line makes that line an ARGUMENT of echo:
#     nothing runs the file. A genuine call split over lines still drives it. Mutant: joining disabled -> the echo cases go RED.
d=$(srcfix contecho_bash $'echo x \\\nbash "${BASH_SOURCE%/*}/lib/x.sh"')
check "echo x \\ newline bash \"BASH_SOURCE/x\" is an echo argument -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix contecho_src $'echo x \\\nsource "${BASH_SOURCE%/*}/lib/x.sh"')
check "echo x \\ newline source \"BASH_SOURCE/x\" is an echo argument -> 1" 1 "$d" "orphaned: _shared/probes/lib/x.sh"
d=$(srcfix contreal_bash $'bash \\\n  "${BASH_SOURCE%/*}/lib/x.sh"')
libdriven "bash \\ newline \"BASH_SOURCE/x\" is one call -> driven" "$d"
d=$(srcfix contreal_src $'source \\\n  "${BASH_SOURCE%/*}/lib/x.sh"')
libdriven "source \\ newline \"BASH_SOURCE/x\" is one call -> driven" "$d"
d=$(srcfix contcomment $'# note \\\nbash "${BASH_SOURCE%/*}/lib/x.sh"')
libdriven "a comment ending in a backslash does not continue -> next line driven" "$d"
d=$(srcfix contmut $'echo x \\\nbash "${BASH_SOURCE%/*}/lib/x.sh"')
mut="$d/probe-wiring.sh"; sed 's/if (cont) {/if (0 \&\& cont) {/' "$PROBE" > "$mut"
if cmp -s "$mut" "$PROBE"; then printf '  FAIL  %-58s\n' "mutant: continuation joining disabled (edit changed nothing)"; failed=$((failed+1))
else
  out=$( cd "$d" && bash "$PROBE" 2>&1 ); rc0=$?
  out2=$( cd "$d" && bash "$mut" 2>&1 ); rc=$?
  if (( rc0 == 1 )) && grep -qF "orphaned: _shared/probes/lib/x.sh" <<<"$out" && ! grep -qF "orphaned: _shared/probes/lib/x.sh" <<<"$out2"; then printf '  ok    %-58s\n' "mutant: joining disabled -> x falsely driven, RED (control orphan)"; ok=$((ok+1))
  echo "MUTATION-RED: joining disabled"
  else printf '  FAIL  %-58s rc=%s\n' "mutant: joining disabled -> RED" "$rc"; failed=$((failed+1)); fi
fi

d=$(srcfix contlast $'bash "${BASH_SOURCE%/*}/lib/x.sh" \\')
libdriven "a continuation on the LAST line still drives (END flush)" "$d"
d=$(srcfix contdq $'B="${BASH_SOURCE%/*}"\nx="a \\\nb" bash "$B/lib/x.sh"')
libdriven "x=\"a \\ newline b\" bash \"\$B/x\" (continuation inside double quotes) -> driven" "$d"
for m in dq end; do
  d=$(srcfix contmut_$m $'B="${BASH_SOURCE%/*}"\nx="a \\\nb" bash "$B/lib/x.sh"')
  [[ $m == end ]] && d=$(srcfix contmut_$m $'bash "${BASH_SOURCE%/*}/lib/x.sh" \\')
  mut="$d/probe-wiring.sh"
  if [[ $m == dq ]]; then litrep "$PROBE" '{ if (c == "\\") { if (i == n) cont = 1; i++; continue } if (c == "\"") q = "" }' '{ if (c == "\\") { i++; continue } if (c == "\"") q = "" }' > "$mut"
  else litrep "$PROBE" 'END { if (buf != "" && bq == "") emit(buf) }' 'END { }' > "$mut"; fi
  if cmp -s "$mut" "$PROBE"; then printf '  FAIL  %-58s\n' "mutant $m (edit changed nothing)"; failed=$((failed+1))
  else
    out=$( cd "$d" && bash "$PROBE" 2>&1 ); out2=$( cd "$d" && bash "$mut" 2>&1 ); rc=$?
    if ! grep -qF "orphaned: _shared/probes/lib/x.sh" <<<"$out" && (( rc == 1 )) && grep -qF "orphaned: _shared/probes/lib/x.sh" <<<"$out2"; then printf '  ok    %-58s\n' "mutant $m dropped -> RED (control GREEN)"; ok=$((ok+1))
    else printf '  FAIL  %-58s rc=%s\n' "mutant $m dropped -> RED" "$rc"; failed=$((failed+1)); fi
  fi
done

# 9. A `sort` THAT ABORTS (the image's Rust coreutils sort exits 134 when it cannot spawn a thread under a low container pids limit) must not read as a
#    result: the probe has three lists read through a sort (the invoker surfaces, the probes, the glob tokens). A stub `sort` aborts at the Nth call, with no
#    output or after printing one line; each of the six cases must refuse with rc 2 and name the abort, and each site's check is mutated away on its own.
mkdir -p "$work/sortstub"
printf '#!/bin/bash\nf="$SORTSTUB_COUNT"; n=0; [ -f "$f" ] && read -r n < "$f"; n=$((n + 1)); printf "%%s\\n" "$n" > "$f"\nif [ "$n" = "$SORTSTUB_FAIL_AT" ]; then\n  if [ "$SORTSTUB_MODE" = partial ]; then IFS= read -r l; printf "%%s\\n" "$l"; fi\n  exit 134\nfi\nexec "$SORTSTUB_REAL" "$@"\n' > "$work/sortstub/sort"
chmod +x "$work/sortstub/sort"
realsort=$(command -v sort)
d=$(fixture sortabort a.sh b.sh -- a.sh b.sh)
sortrun() { # <probe> <fail-at> <mode> -> out, rc
  : > "$work/sortcount"; rm -f "$work/sortcount"
  out=$( cd "$d" && export PATH="$work/sortstub:$PATH" SORTSTUB_COUNT="$work/sortcount" SORTSTUB_FAIL_AT="$2" SORTSTUB_MODE="$3" SORTSTUB_REAL="$realsort"; bash "$1" 2>&1 ); rc=$?
}
sortrun "$PROBE" 0 empty
if (( rc == 0 )); then printf '  ok    %-58s\n' "control: a sort that never aborts -> 0"; ok=$((ok+1)); else printf '  FAIL  %-58s rc=%s\n' "control: a sort that never aborts -> 0" "$rc"; failed=$((failed+1)); fi
site_name=(x surfaces probes globs)
for at in 1 2 3; do
  for mode in empty partial; do
    sortrun "$PROBE" "$at" "$mode"
    if (( rc == 2 )) && grep -qF "sort aborted (rc 134)" <<<"$out" && grep -qF "a partial list is not a result" <<<"$out"; then printf '  ok    %-58s\n' "sort #$at (${site_name[$at]}) aborts ($mode) -> 2, named"; ok=$((ok+1))
    else printf '  FAIL  %-58s rc=%s\n' "sort #$at (${site_name[$at]}) aborts ($mode) -> 2, named" "$rc"; printf '%s\n' "$out" | sed 's/^/          /'; failed=$((failed+1)); fi
  done
done
for at in 1 2 3; do
  mut="$work/probe-sortmut$at.sh"
  case $at in
    1) litrep "$PROBE" '(( src == 0 )) || sort_abort "$src"' ':' > "$mut" ;;
    2) litrep "$PROBE" '(( frc == 0 )) || sort_abort "$frc"' ':' > "$mut" ;;
    3) litrep "$PROBE" '(( grc == 0 )) || sort_abort "$grc"' ':' > "$mut" ;;
  esac
  if cmp -s "$mut" "$PROBE"; then printf '  FAIL  %-58s\n' "mutant: the ${site_name[$at]} check dropped (edit changed nothing)"; failed=$((failed+1)); continue; fi
  sortrun "$mut" "$at" empty
  # p693 guard: the mutant must parse and give its EXACT degraded result per site (surfaces: ZERO-surfaces refusal rc 2; probes: ZERO-probes refusal rc 2; globs: a clean ok rc 0); a crash gives none of them.
  case $at in 1) _w2="found ZERO invoker surfaces"; _wrc=2;; 2) _w2="found ZERO probes"; _wrc=2;; 3) _w2="probe-wiring: ok"; _wrc=0;; esac
  if ! { bash -n "$mut" && (( rc == _wrc )) && grep -qF "$_w2" <<<"$out"; }; then printf '  FAIL  %-58s\n' "mutant: the ${site_name[$at]} check dropped -> does not parse or crashed (guard), not counted as caught"; echo "$ok ok, $((failed+1)) failed"; exit 1; fi
  if ! grep -qF "sort aborted" <<<"$out"; then printf '  ok    %-58s\n' "mutant: the ${site_name[$at]} check dropped -> the abort goes unnamed (RED)"; ok=$((ok+1))
  echo "MUTATION-RED: the ${site_name[$at]} check dropped"
  else printf '  FAIL  %-58s\n' "mutant: the ${site_name[$at]} check dropped -> still named"; failed=$((failed+1)); fi
done

# 23. THE EXCEPTION SCOPE TEST RUNS WITHOUT A FORK PER ENTRY (the dirname of each key is `${e%/*}`; it was `$(dirname)`, 0.35 s of
#     every 0.6 s run, times the 37 module runs of `gates-are-driven-modules`). The answer must stay dirname's: an in-scope exception
#     is listed as excused, an exception of another tree is neither listed nor checked, a missing in-scope one is stale. Mutant:
#     the scope never matches (`.` stands in for the key's directory) -> the stale exception goes unnoticed AND the excuse is not listed.
d=$(fixture exc_scope a.sh -- a.sh)
check "an in-scope exception is listed as excused -> 0" 0 "$d" "excused: _shared/probes/verify-standard.sh"
mkdir -p "$d/tools"; printf '#!/usr/bin/env bash\n' > "$d/tools/s.sh"; printf '\t@bash tools/s.sh\n' >> "$d/Makefile"
out=$( cd "$d" && bash "$PROBE" tools 2>&1 ); rc=$?
if (( rc == 0 )) && ! grep -qF "excused:" <<<"$out"; then printf '  ok    %-58s\n' "another tree's exceptions are neither checked nor listed"; ok=$((ok+1))
else printf '  FAIL  %-58s rc=%s\n' "another tree's exceptions are neither checked nor listed" "$rc"; failed=$((failed+1)); fi
mut="$work/probe-scopemut.sh"
sed 's/ed="${e%\/\*}"; \[\[ "$e" == \*\/\* \]\] || ed=\./ed=./' "$PROBE" > "$mut"
if cmp -s "$mut" "$PROBE"; then printf '  FAIL  %-58s\n' "mutant: the exception scope never matches (edit changed nothing)"; failed=$((failed+1))
else
  d2=$(fixture exc_scope_mut a.sh -- a.sh); rm -f "$d2/_shared/probes/verify-standard.sh"
  out=$( cd "$d2" && bash "$mut" 2>&1 ); rc=$?
  d3=$(fixture exc_scope_mut2 a.sh -- a.sh); out3=$( cd "$d3" && bash "$mut" 2>&1 )
  if (( rc != 2 )) && ! grep -qF "excused: _shared/probes/verify-standard.sh" <<<"$out3"; then printf '  ok    %-58s\n' "mutant: the exception scope never matches -> RED (stale unnoticed, excuse unlisted)"; ok=$((ok+1))
  echo "MUTATION-RED: the exception scope never matches"
  else printf '  FAIL  %-58s rc=%s\n' "mutant: the exception scope never matches -> RED" "$rc"; failed=$((failed+1)); fi
fi

echo "$ok ok, $failed failed"
(( failed == 0 )) || exit 1
