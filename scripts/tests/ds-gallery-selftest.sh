#!/usr/bin/env bash
# ds-gallery-selftest.sh -- the design-system GALLERY (prod-new/modules/design-system/apps/gallery): an app that renders every row of every
# component of the ui package on its own address, and its browser tier (the web app's runner, image and shared support files).
# The default run is hermetic: text checks only, no network, no node, no browser. It proves: the six shared support files and the runner image are
# byte-identical to the web app's (drift is impossible), the web fixture's hash is pinned (so a change to its guard turns this suite red until it is
# ported), rows are DISCOVERED by a glob that covers every rows file of the package (a rows file the gallery would not render fails), the manifest
# declares the app unit with `apps/**` placement and only catalog/workspace dependencies, the ports do not collide with the web app's, the runner
# configuration keeps its flake policy, no spec is focused or skipped, the known-failure list has its pinned size, the README has its section and
# no code comment or README prose names a product. Each rule is proven on a mutated copy (a copy that breaks it must FAIL; the unmutated copy,
# placed the same way, is GREEN first).
# GALLERY_LIVE=1 adds the live section. It EXPECTS to run inside the browser runner's own official image (the tag of e2e/runner-image), as a
# non-root user, with node >=24 <27 and pnpm 10.34.3; it SKIPs when the browsers are absent and never downloads one. It builds a scratch workspace
# of the design-system ALONE (monorepo-root files, tokens, theme, ui, the gallery: no web-react), `pnpm install --ignore-scripts`, runs the type
# check and the unit tests, then the tier the way the monorepo root's CI job runs it (`e2e:prepare`, then `e2e`), compares the passed count with a
# count computed independently from the manifest, and MUTATES the scratch copy of the package and theme: each mutant is proven RED for its stated
# reason after the SAME selection ran GREEN unmutated (the control).
# PKG_SRC=<dir> tests another copy of the gallery. Final line: `<N> ok, <M> failed[, K skipped]`. Exit: 0 all ok - 1 a case failed - 2 cannot run.
set -uo pipefail

# ---- PARTS (case-level split, FLX batch 8: each part <= 15 s at 1 CPU). This file is part a; ds-gallery-{b,c,d,e}-selftest.sh are thin wrappers that
# SOURCE it. The part is DERIVED FROM THE INVOKED FILE NAME ($0; a wrapper that tried to rewrite it, BASH_ARGV0 included, is what the in-suite identity case below exercises), never from the environment: the
# main file run directly is part a, a wrapper runs as the letter in its own name, a file under any other name is refused (exit 2). Part a checks all of
# this in-suite. The suite is cut into REGIONS: `core` (everything outside an `if run_region <name>` block: definitions, the cheap hermetic rules, run by
# every part but COUNTED only by the part that owns `core`, so every later region sees the same state in every part) and the heavy ones, each wrapped in
# `if run_region <name>; then ... end_region; fi` and executed ONLY by its owner. PART_TABLE says who owns what; PART_CASES pins ok + failed + skipped per
# part (a skip on a missing tool replaces a pass: the count is host-invariant), and their sum is the unsplit suite's 221 plus the 2 checks of this block.
unset DS_GALLERY_PART GALLERY_PART PART PL_MANIFEST SP_SCRIPT E2E_GLOBAL_TIMEOUT_MS PWDEBUG FAKE_BUILD   # env that would change which cases run or a verdict: every use sets it inline; PKG_SRC (documented target) and GALLERY_LIVE (live section) stay
PART_TABLE="a:core,write b:hmut c:wrap1,term d:termmut e:sweep,live"
ALL_REGIONS="core write hmut wrap1 term termmut sweep live"
PART_CASES="a:148 b:60 c:5 d:1 e:9"
PARTS_ORIGINAL_CASES=221; PARTS_NEW_CASES=2
SELF="${BASH_SOURCE[0]}"
case $SELF in */*) self_dir="$(cd "${SELF%/*}" && pwd)" ;; *) self_dir="$(pwd)" ;; esac
if [ "$SELF" != "$0" ]; then
  base="${0##*/}"
  case $base in ds-gallery-[bcde]-selftest.sh) PART="${base#ds-gallery-}"; PART="${PART%%-*}" ;; *) echo "ds-gallery-selftest: sourced from '$0', which is not a part file (ds-gallery-{b,c,d,e}-selftest.sh)" >&2; exit 2 ;; esac
  case $0 in */*) pdir="$(cd "${0%/*}" && pwd)" ;; *) pdir="$(pwd)" ;; esac
  [ -f "$0" ] && [ "$pdir" = "$self_dir" ] || { echo "ds-gallery-selftest: part file '$0' is not beside this suite" >&2; exit 2; }
elif [ "${SELF##*/}" = ds-gallery-selftest.sh ]; then PART=a
else echo "ds-gallery-selftest: run as '${SELF##*/}': only ds-gallery-selftest.sh is part a" >&2; exit 2
fi
table_get() { local e; for e in $1; do [ "${e%%:*}" = "$2" ] && { echo "${e#*:}"; return 0; }; done; return 1; }
own_regions() { table_get "$PART_TABLE" "$1" | tr , ' '; }
part_owns() { [[ " $(own_regions "$PART") " == *" $1 "* ]]; }
if [ "${1:-}" = --part-regions ]; then printf 'part=%s\nregions=%s\ncases=%s\n' "$PART" "$(own_regions "$PART")" "$(table_get "$PART_CASES" "$PART")"; exit 0; fi
OWN=0
end_region() { if part_owns core; then OWN=1; else OWN=0; fi; }
run_region() { # <name>: 0 when this part owns the region (and counting is on for its cases); an unknown name is a bug of the suite
  case " $ALL_REGIONS " in *" $1 "*) ;; *) echo "ds-gallery-selftest: unknown region '$1'" >&2; exit 2 ;; esac
  part_owns "$1" || return 1
  OWN=1
}
end_region

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
root_mod="$here/prod-new/modules/monorepo-root"
ds_mod="$here/prod-new/modules/design-system"
web="$here/prod-new/modules/web-react/apps/web"
gal="${PKG_SRC:-$ds_mod/apps/gallery}"
web_fixtures_sha="2abc9df633cb9c5a0d8fd9b9815acc6949a4d7c0fed59b0a78a7dee0ac0511ae" # sha256 of apps/web/e2e/support/fixtures.ts: a deliberate edit of this line follows a port of the guard change
pinned_known_failures=0   # entries of KNOWN_FAILURES in e2e/support/known-failures.ts: growing it is a deliberate edit of this line too
pinned_exceptions=0       # entries of EXCEPTIONS in e2e/support/a11y-policy.ts (a byte copy of the web app's)
runner_pin="1.65.1"
orig_home="$HOME"
orig_tmpdir="${TMPDIR:-/tmp}"   # the tier's full output is saved here (the scratch directory is removed on exit)

# ---- EXTERNAL ANCHORS: the ONE place that lists every piece of text this suite edits in a file OUTSIDE the gallery (the live mutants patch the
# component package's stylesheets and sources and the token file). A change to that package that moves one of these texts strands its mutant:
# the live run would fail minutes in. So the hermetic run checks that each anchor occurs EXACTLY ONCE in its file in the current tree
# (check_anchors below, mutated further down) and the live mutants take their anchors from these variables, never from a literal of their own.
# anchor <variable> <file relative to prod-new/modules/design-system> <exact text>
ANCHOR_FILES=(); ANCHOR_TEXTS=()
anchor() { ANCHOR_FILES+=("$2"); ANCHOR_TEXTS+=("$3"); printf -v "$1" '%s' "$3"; }
F_SW_CSS="packages/ui/src/components/Switch/Switch.css"
F_SW_TSX="packages/ui/src/components/Switch/Switch.tsx"
F_CB_CSS="packages/ui/src/components/Checkbox/Checkbox.css"
F_IN_CSS="packages/ui/src/components/Input/Input.css"
F_BTN_CSS="packages/ui/src/components/Button/Button.css"
F_IB_CSS="packages/ui/src/components/IconButton/IconButton.css"
F_LINK_CSS="packages/ui/src/components/Link/Link.css"
F_RG_CSS="packages/ui/src/components/RadioGroup/RadioGroup.css"
F_TOKENS="packages/tokens/src/json/primitives.json"
anchor A_SW_FOCUS "$F_SW_CSS" $'.ds-switch__control:focus-visible + .ds-switch__track {\n  outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus);'
anchor A_SW_INSET "$F_SW_CSS" $'inset-block-start: 0;\n  inset-inline-start: 0;'
anchor A_SW_FORCED "$F_SW_CSS" $'@media (forced-colors: active) {\n  .ds-switch__thumb {'
anchor A_SW_RING "$F_SW_CSS" $'outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus);\n  outline-offset: var(--ds-border-width-medium);'
anchor A_SW_IMPORT "$F_SW_TSX" "import { cx } from '../../internal/cx.ts';"
anchor A_CB_BOX "$F_CB_CSS" $'inline-size: var(--ds-space-inline-lg);\n  block-size: var(--ds-space-inline-lg);'
anchor A_IN_LABEL "$F_IN_CSS" '.ds-input__label {'
anchor A_ICON_BOX "$F_BTN_CSS" $'.ds-button__icon {\n  display: inline-flex;\n  flex: none;'
anchor A_ICON_SLOT "$F_BTN_CSS" $'.ds-button__icon > :is(svg, img) {\n  flex: none;\n  inline-size: var(--ds-space-inline-lg);\n  block-size: var(--ds-space-inline-lg);'
anchor A_IB_MD "$F_IB_CSS" $'.ds-button.ds-icon-button--md {\n  min-inline-size: var(--ds-control-height-md);'
anchor A_LINK_RULE "$F_LINK_CSS" $'.ds-link:any-link {\n  color: var(--ds-color-text-link);'
anchor A_LINK_STANDALONE "$F_LINK_CSS" $'padding-block: var(--ds-space-inset-sm);\n  padding-inline: var(--ds-space-inline-xs);'
anchor A_RG_RING "$F_RG_CSS" $'.ds-radio-group__control:focus-visible {\n  outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus);'
anchor A_TOKEN_SIZE "$F_TOKENS" '"6": { "$value": "1.5rem" }'

command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 not found" >&2; exit 2; }
[[ -f "$gal/package.json" ]] || { echo "FAIL: no gallery at $gal" >&2; exit 2; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ds-gallery.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export TMPDIR="$tmp" HOME="$tmp/home"; mkdir -p "$HOME"

ok=0; bad=0; skipped=0; extra_bad=0
pass() { [[ $OWN -eq 1 ]] || return 0; ok=$((ok + 1)); echo "ok   $1"; }
fail() { # a failure in core (OWN=0: every part but a runs core uncounted) still turns THIS part red, outside its case count
  [[ $OWN -eq 1 ]] || extra_bad=$((extra_bad + 1)); bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
skip() { [[ $OWN -eq 1 ]] || return 0; skipped=$((skipped + 1)); echo "SKIP $1 -- $2"; }

# THE SUITE'S WRAPPER HEADROOM, ONE NAMED CONSTANT. A piece of the live tier is `pnpm --dir apps/gallery run e2e ...` = `tsc -p e2e/tsconfig.json && playwright test`; the runner's own limit (the config's globalTimeout, derived) starts counting only after
# the work BEFORE it, and the suite's wrapper must outlast that work too or a clean "limit exceeded" becomes an opaque kill. Worst case of those phases, from the code: the type check (unbounded in the script; the suite bounds the same command at TSC_S
# wherever it runs it alone), the shared pre-flight (spawnSync timeout 20_000 in playwright.config.ts), the row manifest (spawnSync timeout 60_000 there), plus a margin for pnpm and node start-up and the config load. Both wrappers (the whole run
# and each piece of the sharded run) allow the runner's limit + WRAP_HEADROOM_S. A hermetic rule below reads the two spawnSync timeouts from the config and fails when they are not the figures stated here.
TSC_S=120; PREFLIGHT_S=20; MANIFEST_S=60; WRAP_MARGIN_S=30
WRAP_HEADROOM_S=$((TSC_S + PREFLIGHT_S + MANIFEST_S + WRAP_MARGIN_S))   # 230 s
WRAP_KILL_S=5   # the grace between the wrapper's TERM and its KILL (timeout -k)
wrap_run() { # [--preview-port=<port>] <runner limit in seconds> <command...>: runs it under limit + WRAP_HEADROOM_S; the wrapper's OWN kill (status 124) prints a line that names it, so it can never be taken for the runner's limit. --preview-port is given ONLY by a caller that started a preview server in this run (the two live callers): without it the sweep looks at the scratch directory alone
  local pv="" lim wl rc o f t0=$SECONDS; if [[ "${1:-}" == --preview-port=* ]]; then pv="${1#--preview-port=}"; shift; fi; lim="$1"; shift; wl=$((lim + $WRAP_HEADROOM_S))
  f="$(mktemp "${TMPDIR:-/tmp}/wrap-out.XXXXXX")" || return 2   # a FILE, not a pipe: a leftover browser or web server holding a pipe open would keep the caller's capture waiting after the kill
  timeout -k "$WRAP_KILL_S" "$wl" "$@" >"$f" 2>&1; rc=$?   # -k: a child that ignores TERM is killed WRAP_KILL_S seconds later; timeout signals its whole process group, not only the child
  o="$(<"$f")"; rm -f "$f"
  [[ -n "$o" ]] && printf '%s\n' "$o"
  if [[ $rc -eq 124 || ( $rc -eq 137 && $((SECONDS - t0)) -ge $((wl - 1)) ) ]]; then   # 137 = the KILL after the grace, counted as the wrapper's only when its own time had really run out
    rc=124; wrap_sweep "$pv"
    # what the wrapper KNOWS is that it stopped the run; WHOSE limit came first is decided from the output: the runner's own timeout line (is_runner_limit_line, the one recogniser tier_first_error uses too)
    if is_runner_limit_line "$o"; then echo "the runner's limit fired and the run did not exit afterwards; the wrapper stopped it after ${wl} s (the runner's limit ${lim} s + $WRAP_HEADROOM_S s of headroom): the runner's own timeout line is in this output"
    else echo "the wrapper stopped the run; the runner's limit had NOT fired (the phases before it ran long): it ran past ${wl} s (the runner's limit ${lim} s + $WRAP_HEADROOM_S s of headroom) and the runner's own timeout line is NOT in this output"; fi
  fi
  return $rc
}
is_runner_limit_line() { # <text>: 0 when it holds the runner's own GLOBAL-limit line ("Timed out waiting 360s for ..."); the web server's "Timed out waiting 120000ms from config.webServer" is not it (ms, not s)
  local re='Timed out waiting [0-9.]+s for '; [[ "$1" =~ $re ]]
}
WRAP_PORT="$(sed -n 's/^export const APP_PORT = \([0-9][0-9]*\);.*/\1/p' "$gal/e2e/support/constants.ts" 2>/dev/null | head -n 1)"
wrap_cwd_in_scratch() { # <pid>: 0 when the process's working directory (Linux /proc; no /proc, no proof) is under this run's scratch directory
  local c t; c="$(readlink "/proc/$1/cwd" 2>/dev/null)" || return 1; t="$(cd "$tmp" 2>/dev/null && pwd -P)" || return 1; [[ -n "$c" && -n "$t" && "$c/" == "$t/"* ]]
}
wrap_sweep() { # [<preview port>]: stops what a killed run may have left, SCOPED to this run. SELECTION RULE: a process whose command line holds this run's scratch directory (the runner's browsers keep their profile under TMPDIR); and, only when the caller names a preview port (a live caller that started the gallery's preview server in THIS run), a `vite preview --port <port>` process whose working directory is under the scratch directory too (the server is started by the config with the workspace as its cwd, its command line carries nothing run-specific). Without the port argument the port is not looked at at all. The one risk that remains: another process of this user, started from inside this run's scratch directory, with that port. Exact pids, never a pattern kill
  local pv="${1:-}" pid args pids=() p list anc=" $$ ${BASHPID:-$$} " n i live f
  list="$(ps -ww -ax -o pid=,args= 2>/dev/null)"   # -ww: the full command line, never cut to the terminal width (procps cuts when stdout is not a tty)
  if [[ -z "$list" && -d /proc/self ]]; then list="$(for f in /proc/[0-9]*/cmdline; do p="${f#/proc/}"; p="${p%/cmdline}"; printf '%s ' "$p"; tr '\0' ' ' <"$f" 2>/dev/null; echo; done)"; fi
  if [[ -z "$list" ]]; then echo "warning: wrap_sweep could not list processes (ps failed, no /proc): nothing swept" >&2; return 0; fi
  p=$$; n=0; while [[ -n "$p" && "$p" -gt 1 && $n -lt 64 ]]; do p="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"; anc+="$p "; n=$((n + 1)); done   # the whole ancestor chain (the runner above the suite may carry the scratch path in its own arguments) is never swept
  while read -r pid args; do
    [[ "$anc" == *" $pid "* ]] && continue
    if [[ "$args" == *"$tmp/"* ]]; then pids+=("$pid")
    elif [[ -n "$pv" && "$args" == *vite*preview*"--port $pv "* ]] && wrap_cwd_in_scratch "$pid"; then pids+=("$pid"); fi
  done <<<"$list"
  [[ ${#pids[@]} -gt 0 ]] || return 0
  kill -TERM "${pids[@]}" 2>/dev/null
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do live=0; for p in "${pids[@]}"; do wrap_alive "$p" && live=1; done; [[ $live -eq 0 ]] && return 0; sleep 0.1; done   # bounded wait (2 s) for the TERM to take effect
  for p in "${pids[@]}"; do wrap_alive "$p" && kill -KILL "$p" 2>/dev/null; done
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do live=0; for p in "${pids[@]}"; do wrap_alive "$p" && live=1; done; [[ $live -eq 0 ]] && return 0; sleep 0.1; done   # and 2 s for the KILL
  return 0
}
wrap_alive() { # <pid>: 0 when it is a LIVE process; a zombie (killed, not yet reaped: with no init that reaps, e.g. a container whose pid 1 is not one, it stays) is gone, though kill -0 still answers for it
  local s st; kill -0 "$1" 2>/dev/null || return 1; s="$(ps -o stat= -p "$1" 2>/dev/null)"
  if [[ -z "$s" && -r "/proc/$1/stat" ]]; then st="$(<"/proc/$1/stat")"; s="${st##*) }"; fi   # no ps: the state letter of /proc/<pid>/stat (the field after the command's closing parenthesis); Z = zombie
  [[ "$s" != Z* ]]
}
report() { # <python output lines: "ok   x" / "FAIL x" / "SKIP x -- why">
  local l
  while IFS= read -r l; do
    case "$l" in
      "ok   "*) pass "${l#ok   }";;
      "FAIL "*) fail "${l#FAIL }";;
      "SKIP "*) l="${l#SKIP }"; skip "${l%% -- *}" "${l#* -- }";;
    esac
  done <<<"$1"
}

# ---- the parts themselves (part a): the table tiles the regions, the pins sum to the unsplit suite, every wrapper resolves to its OWN letter whatever the environment
# says, a copy under another name is refused. An orphan region (one the table does not list, or a table row with no region) FAILS in every part that runs.
parts_problem() { # prints the first problem, or nothing
  local e l n src_regions r seen="" pins=0 labels=""
  for e in $PART_TABLE; do labels="$labels${e%%:*}"; done
  [[ "$labels" == abcde ]] || { echo "the part labels are '$labels', expected exactly a b c d e once each, in order"; return; }
  for e in $PART_TABLE; do for r in $(tr , ' ' <<<"${e#*:}"); do
    [[ " $seen " != *" $r "* ]] || { echo "region '$r' is owned by two parts"; return; }
    seen="$seen $r"
  done; done
  src_regions="core $(grep -E '^if run_region [a-z0-9]+; then$' "$SELF" | sed -E 's/^if run_region ([a-z0-9]+); then$/\1/' | sort | tr '\n' ' ')"
  [[ "$(tr ' ' '\n' <<<"$src_regions" | grep -v '^$' | sort | tr '\n' ' ')" == "$(tr ' ' '\n' <<<"$ALL_REGIONS" | sort | tr '\n' ' ')" ]] || { echo "the regions in the source ($src_regions) are not the declared ALL_REGIONS ($ALL_REGIONS): an orphan region"; return; }
  [[ "$(tr ' ' '\n' <<<"$seen" | grep -v '^$' | sort | tr '\n' ' ')" == "$(tr ' ' '\n' <<<"$ALL_REGIONS" | sort | tr '\n' ' ')" ]] || { echo "the table owns '$seen' but the regions are '$ALL_REGIONS': a region with no owner or an owner of nothing"; return; }
  for e in $PART_CASES; do case ${e#*:} in ''|*[!0-9]*) echo "malformed pin '$e'"; return ;; esac; pins=$((pins + ${e#*:})); done
  [[ "$pins" -eq $((PARTS_ORIGINAL_CASES + PARTS_NEW_CASES)) ]] || { echo "the pins sum to $pins, the unsplit suite's $PARTS_ORIGINAL_CASES cases plus $PARTS_NEW_CASES new ones are $((PARTS_ORIGINAL_CASES + PARTS_NEW_CASES))"; return; }
  for l in b c d e; do [[ -f "$self_dir/ds-gallery-$l-selftest.sh" ]] || { echo "part file ds-gallery-$l-selftest.sh is missing"; return; }; done
}
pp="$(parts_problem)"
if [[ -n "$pp" ]]; then   # every part reports it (not as one of its cases): a broken table must not hide behind the part that does not own core
  bad=$((bad + 1)); extra_bad=$((extra_bad + 1)); echo "FAIL parts: $pp"
elif [[ "$PART" == a ]]; then pass "the parts tile the suite: regions owned exactly once ($ALL_REGIONS), pins sum to $((PARTS_ORIGINAL_CASES + PARTS_NEW_CASES)), the four part files exist"; fi
if [[ "$PART" == a ]]; then
  idd="$tmp/ident"; mkdir -p "$idd"; cp "$self_dir"/ds-gallery-selftest.sh "$self_dir"/ds-gallery-[bcde]-selftest.sh "$idd/"
  part_of() { env -u PKG_SRC "${@:2}" "$BASH" "$1" --part-regions 2>/dev/null; }
  want_of() { printf 'part=%s\nregions=%s\ncases=%s' "$1" "$(own_regions "$1")" "$(table_get "$PART_CASES" "$1")"; }
  ident_bad=""
  for l in a b c d e; do
    f="$idd/ds-gallery-$l-selftest.sh"; [[ $l == a ]] && f="$idd/ds-gallery-selftest.sh"
    for sel in "PART=a" "PART=e" "DS_GALLERY_PART=b" "GALLERY_PART=c"; do   # any selector exported never moves a part
      out="$(part_of "$f" "$sel" DS_GALLERY_PART=${sel#*=} PART=${sel#*=})"
      [[ "$out" == "$(want_of "$l")" ]] || ident_bad="$ident_bad; $l with $sel ran '$(tr '\n' ' ' <<<"$out")'"
    done
  done
  sed 's|^\. |PART=b; DS_GALLERY_PART=b; . |' "$idd/ds-gallery-c-selftest.sh" >"$idd/ds-gallery-c-selftest.sh.new"; cmp -s "$idd/ds-gallery-c-selftest.sh" "$idd/ds-gallery-c-selftest.sh.new" && ident_bad="$ident_bad; the lying-wrapper fixture did not change the wrapper"
  mv "$idd/ds-gallery-c-selftest.sh.new" "$idd/ds-gallery-c-selftest.sh"
  [[ "$(part_of "$idd/ds-gallery-c-selftest.sh")" == "$(want_of c)" ]] || ident_bad="$ident_bad; a wrapper c that sets PART=b ran another part"
  cp "$idd/ds-gallery-d-selftest.sh" "$idd/ds-gallery-x-selftest.sh"; cp "$idd/ds-gallery-d-selftest.sh" "$idd/other.sh"; cp "$idd/ds-gallery-selftest.sh" "$idd/ds-gallery-b-selftest.sh"
  for f in ds-gallery-x-selftest.sh other.sh ds-gallery-b-selftest.sh; do env "$BASH" "$idd/$f" --part-regions >/dev/null 2>&1; [[ $? -eq 2 ]] || ident_bad="$ident_bad; '$f' was not refused (exit 2)"; done
  letters="$(for l in b c d e; do part_of "$self_dir/ds-gallery-$l-selftest.sh" | head -1; done | sort -u | wc -l | tr -d ' ')"
  [[ "$letters" == 4 ]] || ident_bad="$ident_bad; the four wrappers resolve to $letters distinct parts"
  if [[ -z "$ident_bad" ]]; then pass "part identity: the letter in the file name, whatever PART / DS_GALLERY_PART / GALLERY_PART say; all four wrappers resolve to their own letter and region set; a wrapper that sets PART itself, a wrapper under another name and the main file under a part name are refused"
  else fail "part identity" "${ident_bad#; }"; fi
  rm -rf "$idd"
fi

# ---- ONE reader of the tier's shape (the checker below, the fixtures and the live run all use it): `tier_union.py`. It parses the gallery's spec table (constants.ts, SPEC_TABLE_JSON: which
# projects run which spec, how many tests a spec makes per row and fixed) and the limit's constants (time-limit.ts) by strict rules, and from them: the file-set rule (every e2e/*.spec.ts is a key
# of the table and every key a file), the expected test set and count, the union of a run's pieces (ONE piece for a whole run, many for a sharded one), the count at which the ceiling trips with its
# early warning, and the speed figures of a run. This suite keeps no table of its own: a spec added, removed or moved changes what it expects. It judges the SET only; whether the counts are green is the caller's.
union_script="$tmp/tier_union.py"
export TIER_UNION="$union_script"
cat >"$union_script" <<'PYUN'
import json, os, re, sys

# THE TIER'S SHAPE IS READ, NEVER RESTATED HERE. `load(constants.ts)` parses the one spec table of the gallery (constants.ts, SPEC_TABLE_JSON) and its project list (PROJECT_DEFS) by a
# STRICT rule (each is one exact block of that file; anything else is an error, not a guess), so a spec added, removed or moved between projects changes what this checker expects, and a
# spec file that is not a key of the table (or a key with no file) is refused (`file_problems`). The runner needs node, this does not: the live run also asks the module itself for the
# table and requires it to equal what is parsed here.
PROJECTS = []
SPECS = {}   # spec file -> (projects it runs in, title patterns per row, fixed titles)
TABLE = {}

def parse(text):
    blk = re.findall(r"export const PROJECT_DEFS = \[\n(.*?)\n\] as const;", text, re.S)
    if len(blk) != 1:
        raise ValueError("constants.ts: PROJECT_DEFS is not exactly one block")
    lines = blk[0].split("\n")
    projects = [m.group(1) if m else None for m in (re.fullmatch(r"  \{ name: '([a-z-]+)', width: \d+, scheme: '(?:light|dark)' \},", l) for l in lines)]
    if None in projects or not projects:
        raise ValueError("constants.ts: a PROJECT_DEFS line is not `{ name: '..', width: N, scheme: 'light|dark' },`")
    js = re.findall(r"export const SPEC_TABLE_JSON = `(.*?)`;", text, re.S)
    if len(js) != 1:
        raise ValueError("constants.ts: SPEC_TABLE_JSON is not exactly one template literal")
    table = json.loads(js[0])
    specs = {}
    for f, row in table.items():
        if not re.fullmatch(r"[a-z0-9-]+\.spec\.ts", f):
            raise ValueError("spec table: %r is not a spec file name" % f)
        if not isinstance(row, dict) or sorted(row) != ["fixed", "perRow", "projects"]:
            raise ValueError("spec table: %s must have exactly projects, perRow and fixed" % f)
        for k in ("perRow", "fixed"):
            if not isinstance(row[k], list) or not all(isinstance(t, str) and t for t in row[k]):
                raise ValueError("spec table: %s.%s is not a list of non-empty strings" % (f, k))
        runs = projects if row["projects"] == "all" else row["projects"]
        if not isinstance(runs, list) or not runs or any(p not in projects for p in runs):
            raise ValueError("spec table: %s names no project or an unknown one" % f)
        specs[f] = (runs, row["perRow"], row["fixed"])
    return projects, specs, table

def load(path):
    global PROJECTS, SPECS, TABLE
    PROJECTS, SPECS, TABLE = parse(open(path, encoding="utf-8").read())

def file_problems(directory):
    files = sorted(f for f in os.listdir(directory) if f.endswith(".spec.ts"))
    out = []
    extra = [f for f in files if f not in SPECS]
    gone = [f for f in SPECS if f not in files]
    if extra:
        out.append("spec file(s) with no row in the table: %s" % ", ".join(extra))
    if gone:
        out.append("table row(s) with no spec file: %s" % ", ".join(gone))
    return out

def expected_keys(rows, projects=None):
    keys = []
    for p in (PROJECTS if projects is None else projects):
        for spec, (runs_in, per_row, fixed) in SPECS.items():
            if p not in runs_in:
                continue
            for r in rows:
                for pat in per_row:
                    keys.append("%s|%s|%s" % (p, spec, pat.format(c=r["component"], i=r["id"])))
            for t in fixed:
                keys.append("%s|%s|%s" % (p, spec, t))
    return keys

def tests_per_row():
    # how many tests ONE more row adds to the whole tier
    return sum(len(per_row) for p in PROJECTS for (runs_in, per_row, _f) in SPECS.values() if p in runs_in)

# THE LIMIT'S CONSTANTS are read from time-limit.ts (one `export const NAME = n;` line each), so the count at which the tier trips is computed from them, not written twice.
def limits(text):
    out = {}
    for k in ("WORKERS", "BASE_MS", "PER_TEST_MS", "CEILING_MS"):
        m = re.findall(r"^export const %s = ([0-9_]+);$" % k, text, re.M)
        if len(m) != 1:
            raise ValueError("time-limit.ts: %s is not exactly one `export const %s = <number>;` line" % (k, k))
        out[k] = int(m[0].replace("_", ""))
    return out

def largest_single_run(L):
    # the largest test count whose derived limit (base + tests x per-test / workers) still fits the ceiling: time-limit.ts's largestSingleRunTests, in integer arithmetic
    return ((L["CEILING_MS"] - L["BASE_MS"]) * L["WORKERS"]) // L["PER_TEST_MS"]

def plan_expected(L, rows, workers, repeat, mode, projects, env_ms, pwdebug):
    # THE PLAN OF A COMMAND LINE, computed here from the constants and the spec table alone (not from time-limit.ts's code): the tests of the selected projects (the whole tier when none), the
    # limit in ms and the mode, for the SHAPE the caller states (workers, repeats, mode). derived = the size's own limit (two workers, no repeat; REFUSED past the ceiling); scaled = the same
    # arithmetic with fewer workers and repeats counted, held to the ceiling; ceiling = a line whose cost is not modelled (the size without the repeats, the ceiling); listing = the ceiling, never
    # lowered. The environment may only LOWER a limit (E2E_GLOBAL_TIMEOUT_MS); PWDEBUG other than unset/empty/0/false turns any run into a ceiling run, as the config's wiring passes both.
    base = len(expected_keys(rows, projects or None))
    if pwdebug not in (None, "", "0", "false") and mode in ("derived", "scaled"):
        mode = "ceiling"
    tests = base if mode == "ceiling" else base * repeat
    derived = -(-(L["BASE_MS"] * workers + tests * L["PER_TEST_MS"]) // workers)
    def lowered(ms):
        try:
            v = float(env_ms)
        except (TypeError, ValueError):
            return ms
        return min(v, ms) if v == v and v not in (float("inf"), float("-inf")) and v > 0 else ms
    if mode == "listing":
        ms = L["CEILING_MS"]
    elif mode == "ceiling":
        ms = lowered(L["CEILING_MS"])
    elif mode == "scaled":
        ms = lowered(min(derived, L["CEILING_MS"]))
    elif mode == "derived":
        if derived > L["CEILING_MS"]:
            return "REFUSED"
        ms = lowered(derived)
    else:
        raise ValueError("unknown mode %r" % mode)
    return "%d %s %s" % (tests, int(ms) if ms == int(ms) else ms, mode)

def headroom(L, rows, by_piece=False):
    # by_piece=False: the whole tier as ONE run (the default shape of a run, the one the config refuses past the ceiling). by_piece=True: the tier is sharded (e2e/shards, one CI job per project,
    # each piece bounded by its own derived limit), so the count that meets the ceiling is the LARGEST piece's; the whole tier's count is still printed.
    rs = [{"component": "c", "id": str(i)} for i in range(rows)]
    total = len(expected_keys(rs))
    last = largest_single_run(L)
    trips = last + 1
    if by_piece:
        counts = {p: len(expected_keys(rs, [p])) for p in PROJECTS}
        big = max(counts, key=lambda p: counts[p])
        tests = counts[big]
        per_row = max(sum(len(pr) for (ri, pr, _f) in SPECS.values() if p in ri) for p in PROJECTS)
        what = "%d rows make %d tests in the largest of %d pieces (%s; %d in all)" % (rows, tests, len(PROJECTS), big, total)
    else:
        tests = total
        per_row = tests_per_row()
        what = "%d rows make %d tests" % (rows, tests)
    left = max(0, (last - tests) // per_row) if per_row else 0
    if tests > last:
        status = "OVER"
    elif tests * 10 >= trips * 9:
        status = "WARN"
    else:
        status = "OK"
    return status, "HEADROOM %s: %s; the ceiling trips at %d tests (%d fit one run); %d more row(s) fit before it, and the early warning starts at %d tests" % (
        status, what, trips, last, left, -(-trips * 9 // 10))

# THE SPEED FIGURE (mean duration of one test, from the runner's JSON report). Measured on this tier at 931 tests in the runner's own image, one container with 2 CPUs: 0.61 s a test on a quiet host (host
# load average 4 to 8). Above 1.5 x that (0.92 s) the line WARNS and prints the figures; it never fails on speed. A FAIL threshold was removed because it could not fire on a green run: the durations of a run
# sum to at most workers x wall, and the wall is bounded by the time limit, so a run that finishes inside its limit has a mean of at most about (limit x workers / tests), which for the derived limit is
# PER_TEST_MS plus a share of BASE_MS: the time limit trips BEFORE any mean past that, and the limit is the hard bound. (The 1.17 s figure of time-limit.ts is an estimate from a run that timed out, not a mean of reported durations.)
SPEED_WARN_MS = 920

def speed(pieces):
    # pieces: [(name, report dict, wall seconds, limit ms)]. Returns (status, line): the mean test duration over every test of every piece, and the largest share of a limit a piece used.
    total = 0.0
    n = 0
    share = (0.0, "")
    def walk(suite):
        nonlocal total, n
        for spec in suite.get("specs", []):
            for t in spec.get("tests", []):
                n += 1
                total += sum(r.get("duration", 0) for r in t.get("results", []))
        for s in suite.get("suites", []):
            walk(s)
    for name, rep, wall, limit_ms in pieces:
        for s in rep.get("suites", []):
            walk(s)
        pct = 100.0 * wall * 1000 / limit_ms if limit_ms else 0.0
        if pct >= share[0]:
            share = (pct, name)
    if n == 0:
        return "FAIL", "SPEED FAIL: the reports hold no test"
    mean = total / n
    status = "WARN" if mean > SPEED_WARN_MS else "OK"
    return status, "SPEED %s: mean test duration %.2f s over %d tests (warn above %.2f s; the time limit is the hard bound); %d%% of the limit used (largest piece: %s)" % (
        status, mean / 1000, n, SPEED_WARN_MS / 1000, round(share[0]), share[1])

def outcomes(report):
    # one (key, outcome) per test entry of a runner JSON report; a test with no result at all did not run
    out = []
    def walk(suite):
        for spec in suite.get("specs", []):
            for t in spec.get("tests", []):
                key = "%s|%s|%s" % (t.get("projectName"), spec.get("file", suite.get("file")), spec.get("title"))
                if not t.get("results"):
                    out.append((key, "notrun"))
                else:
                    out.append((key, {"expected": "passed", "unexpected": "failed", "flaky": "flaky", "skipped": "skipped"}.get(t.get("status"), "unknown")))
        for s in suite.get("suites", []):
            walk(s)
    for s in report.get("suites", []):
        walk(s)
    return out

def union_verdict(rows, pieces):
    # pieces: {name: report dict, or None when the piece produced no report}. ONE piece (a whole run) or many (a sharded one): the same code. Returns (ok, one line).
    want = expected_keys(rows)
    problems = []
    seen = {}
    counts = {"passed": 0, "failed": 0, "flaky": 0, "skipped": 0}
    for name, rep in pieces.items():
        if rep is None:
            problems.append("piece %s has no report" % name)
            continue
        for key, o in outcomes(rep):
            seen.setdefault(key, []).append(o)
            if o in counts:
                counts[o] += 1
    wanted = set(want)
    missing = sorted(k for k in wanted if not [o for o in seen.get(k, []) if o != "notrun"])
    twice = sorted(k for k in wanted if len(seen.get(k, [])) > 1)
    extra = sorted(k for k in seen if k not in wanted)
    unknown = sorted(k for k, v in seen.items() if "unknown" in v)
    if missing:
        problems.append("%d expected test(s) missing or not run (first: %s)" % (len(missing), missing[0]))
    if twice:
        problems.append("%d test(s) reported twice (first: %s)" % (len(twice), twice[0]))
    if extra:
        problems.append("%d test(s) not in the manifest's set (first: %s)" % (len(extra), extra[0]))
    if unknown:
        problems.append("%d test(s) with an outcome nobody knows (first: %s)" % (len(unknown), unknown[0]))
    total = sum(counts.values())
    if total != len(want) and not problems:
        problems.append("the pieces report %d tests and the manifest expects %d" % (total, len(want)))
    line = "total=%d expected=%d passed=%d failed=%d flaky=%d skipped=%d" % (total, len(want), counts["passed"], counts["failed"], counts["flaky"], counts["skipped"])
    if problems:
        return False, "UNION BAD: " + "; ".join(problems) + "; " + line
    return True, "UNION OK " + line

def main(argv):
    # tier_union.py --constants=<constants.ts> <mode...>; modes: --projects | --count <manifest.json> [project] | --files <e2e dir> | --specs-json | --per-row |
    #   --headroom <time-limit.ts> <rows> | --rows-estimate <rows dir> | --speed <name=report.json:wall_s:limit_ms>... | <manifest.json> <name=report.json>...
    if not argv or not argv[0].startswith("--constants="):
        print("usage: tier_union.py --constants=<constants.ts> ..."); return 2
    try:
        load(argv[0][len("--constants="):])
    except (OSError, ValueError) as e:
        print("SPECS BAD: %s" % e); return 1
    argv = argv[1:]
    if argv and argv[0] == "--projects":
        print(" ".join(PROJECTS)); return 0
    if argv and argv[0] == "--specs-json":
        print(json.dumps(TABLE, sort_keys=True)); return 0
    if argv and argv[0] == "--per-row":
        print(tests_per_row()); return 0
    if argv and argv[0] == "--files":
        probs = file_problems(argv[1])
        if probs:
            print("SPECS BAD: " + "; ".join(probs)); return 1
        print("SPECS OK: %d spec file(s) = the %d row(s) of the table, %d project(s)" % (len(SPECS), len(SPECS), len(PROJECTS))); return 0
    if argv and argv[0] == "--count":
        rows = json.load(open(argv[1]))["rows"]
        print(len(expected_keys(rows, [argv[2]] if len(argv) > 2 else None)), len(rows)); return 0
    if argv and argv[0] == "--help-drift":
        # --help-drift <time-limit.ts>, the text of `playwright test --help` on stdin: every option the help lists must be in the scanner's table with the arity the help shows (a value
        # `<..>` in VALUE_OPTIONS, `[..]` there and in OPTIONAL_VALUE_OPTIONS, none in BOOLEAN_OPTIONS), and the table must list nothing the help lacks; a runner upgrade that adds a
        # value-taking option would otherwise reopen the bypass the table closes
        text = open(argv[1], encoding="utf-8").read()
        sets = {}
        for name in ("VALUE_OPTIONS", "OPTIONAL_VALUE_OPTIONS", "BOOLEAN_OPTIONS"):
            m = re.findall(r"^export const %s: ReadonlySet<string> = new Set\(\[(.*?)\]\);$" % name, text, re.M | re.S)
            if len(m) != 1:
                print("HELP BAD: time-limit.ts: %s is not exactly one `export const %s: ReadonlySet<string> = new Set([...]);`" % (name, name)); return 1
            sets[name] = set(re.findall(r"'(-[^']+)'", m[0]))
        # the table's two more facts: the variadic options (`<name...>`) and the short->long aliases; the help's own are compared below (an upgrade that makes an option variadic, or renames an alias, changes what a token IS)
        m = re.findall(r"^export const VARIADIC_OPTIONS: ReadonlySet<string> = new Set\(\[(.*?)\]\);$", text, re.M | re.S)
        if len(m) != 1:
            print("HELP BAD: time-limit.ts: VARIADIC_OPTIONS is not exactly one `export const VARIADIC_OPTIONS: ReadonlySet<string> = new Set([...]);`"); return 1
        table_variadic = set(re.findall(r"'(-[^']+)'", m[0]))
        m = re.findall(r"^export const SHORT_TO_LONG: Readonly<Record<string, string>> = \{(.*?)\};$", text, re.M | re.S)
        if len(m) != 1:
            print("HELP BAD: time-limit.ts: SHORT_TO_LONG is not exactly one `export const SHORT_TO_LONG: Readonly<Record<string, string>> = {...};`"); return 1
        table_alias = set(re.findall(r"'(-[^']+)': '(-[^']+)'", m[0]))
        listed, probs, help_variadic, help_alias = set(), [], set(), set()
        for line in sys.stdin.read().splitlines():
            m = re.match(r"^ {2}(-[^ ,]+(?:, -[^ ,]+)?)(?: ([<\[])(\S*))?(?: {2,}|$)", line)
            if not m:
                continue
            flags_of_line = m.group(1).split(", ")
            if len(flags_of_line) == 2:
                help_alias.add((flags_of_line[0], flags_of_line[1]))
            if m.group(3) is not None and "..." in m.group(3):
                help_variadic.add(flags_of_line[-1])
            for flag in flags_of_line:
                listed.add(flag)
                kind = m.group(2)
                if kind is None:
                    ok = flag in sets["BOOLEAN_OPTIONS"] and flag not in sets["VALUE_OPTIONS"]
                else:
                    ok = flag in sets["VALUE_OPTIONS"] and flag not in sets["BOOLEAN_OPTIONS"] and ((flag in sets["OPTIONAL_VALUE_OPTIONS"]) == (kind == "["))
                if not ok:
                    probs.append("%s (%s) is not in the table as the help shows it" % (flag, {None: "no value", "<": "a value", "[": "an optional value"}[kind]))
        if not listed:
            print("HELP BAD: no option found in the help text"); return 1
        if help_variadic != table_variadic:
            probs.append("variadic option(s) differ: the help has %s, the table's VARIADIC_OPTIONS has %s" % (sorted(help_variadic), sorted(table_variadic)))
        if help_alias != table_alias:
            probs.append("alias(es) differ: the help has %s, the table's SHORT_TO_LONG has %s" % (sorted(help_alias), sorted(table_alias)))
        extra = sorted((sets["VALUE_OPTIONS"] | sets["BOOLEAN_OPTIONS"]) - listed)
        if extra:
            probs.append("the table lists option(s) the help lacks: %s" % ", ".join(extra))
        if probs:
            print("HELP DRIFT: " + "; ".join(probs)); return 1
        print("HELP OK: %d option flag(s), %d value-taking, %d boolean" % (len(listed), len(sets["VALUE_OPTIONS"]), len(sets["BOOLEAN_OPTIONS"]))); return 0
    if argv and argv[0] == "--plan":
        # --plan <time-limit.ts> <manifest.json> <workers> <repeat> <mode> [project...]: "<tests> <ms> <mode>" the shape's plan, or REFUSED (the environment is read here as the config reads it)
        L = limits(open(argv[1], encoding="utf-8").read())
        print(plan_expected(L, json.load(open(argv[2]))["rows"], int(argv[3]), int(argv[4]), argv[5], argv[6:], os.environ.get("E2E_GLOBAL_TIMEOUT_MS"), os.environ.get("PWDEBUG"))); return 0
    if argv and argv[0] == "--headroom":
        status, line = headroom(limits(open(argv[1], encoding="utf-8").read()), int(argv[2]), "--by-piece" in argv[3:])
        print(line); return 0 if status != "OVER" else 1
    if argv and argv[0] == "--rows-estimate":
        # a TEXT count of the `state:` keys of the package's rows files: an ESTIMATE for the hermetic run (rows made another way are missed), the live run uses the manifest
        d = argv[1]
        print(sum(len(re.findall(r"\bstate:", open(os.path.join(d, f), encoding="utf-8").read())) for f in sorted(os.listdir(d)) if f.endswith(".rows.tsx"))); return 0
    if argv and argv[0] == "--speed":
        pieces = []
        for a in argv[1:]:
            name, _, rest = a.partition("=")
            path, wall, lim = rest.rsplit(":", 2)
            pieces.append((name, json.load(open(path)), float(wall), float(lim)))
        status, line = speed(pieces)
        print(line); return 0 if status != "FAIL" else 1
    rows = json.load(open(argv[0]))["rows"]
    pieces = {}
    for a in argv[1:]:
        name, _, path = a.partition("=")
        try:
            pieces[name] = json.load(open(path))
        except (OSError, ValueError):
            pieces[name] = None
    ok, line = union_verdict(rows, pieces)
    print(line)
    return 0 if ok else 1

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
PYUN

# ---- hermetic rules, written once as a python checker that reads ONE placement of the gallery, the web app, the ui rows directory and the manifest
checker="$tmp/check.py"
cat >"$checker" <<'PY'
import fnmatch, hashlib, json, os, re, sys
RX_AFTER = "[({,:=!&|?;"   # a `/` after one of these opens a regular expression literal, after anything else it is a division
def lit_end(s, i, prev):
    """The end of the string or regular-expression literal that starts at s[i] (None: none starts there). An escape skips one character; a regex's character class may hold a `/`."""
    c = s[i]
    if c in "'\"`":
        j = i + 1
        while j < len(s) and s[j] != c: j += 2 if s[j] == "\\" else 1
        return j + 1
    if c == "/" and prev in RX_AFTER and s[i + 1:i + 2] not in ("/", "*"):
        j, cls = i + 1, False
        while j < len(s) and (cls or s[j] != "/"):
            if s[j] == "\\": j += 1
            elif s[j] == "[": cls = True
            elif s[j] == "]": cls = False
            j += 1
        return j + 1
    return None
def blank_comments(s):
    """The text with every `//` and `/* */` comment replaced by spaces (newlines kept), strings and regex literals skipped whole so a `//` inside one is not a comment."""
    out, i, n, prev = [], 0, len(s), ";"
    while i < n:
        c = s[i]
        if c == "/" and s[i + 1:i + 2] == "/":
            j = s.find("\n", i); j = n if j < 0 else j
            out.append(" " * (j - i)); i = j; continue
        if c == "/" and s[i + 1:i + 2] == "*":
            j = s.find("*/", i + 2); j = n if j < 0 else j + 2
            out.append(re.sub(r"[^\n]", " ", s[i:j])); i = j; continue
        j = lit_end(s, i, prev)
        if j is not None:
            out.append(s[i:j]); i, prev = j, c; continue
        out.append(c)
        if not c.isspace(): prev = c
        i += 1
    return "".join(out)
def lex(s, i):
    """Tokens (kind, text, position) of comment-free text from s[i]: id (a word or number), lit (a string or a regex literal), p (one other character)."""
    toks, n, prev = [], len(s), ";"
    while i < n:
        c = s[i]
        if c.isspace(): i += 1; continue
        j = lit_end(s, i, prev)
        if j is not None: toks.append(("lit", s[i:j], i)); i, prev = j, c; continue
        m = re.compile(r"[A-Za-z0-9_$]+").match(s, i)
        if m: toks.append(("id", m.group(0), i)); i, prev = m.end(), "a"; continue
        toks.append(("p", c, i)); prev = c; i += 1
    return toks
def declaration(src, name):
    """(tokens after `export const <name>`, initializer index, error): the declaration is looked for OUTSIDE comments, at the start of a line; (None, 0, None): there is none."""
    text = blank_comments(src)
    m = re.search(r"(?m)^export\s+const\s+" + re.escape(name) + r"\b", text)
    if not m: return None, 0, None
    toks, k, depth = lex(text, m.end()), 0, 0
    while k < len(toks):   # the type annotation, up to the `=` outside any bracket (a `;` inside braces of the annotation is fine, one outside means no initializer)
        kind, t, pos = toks[k]
        if kind == "p" and t in "([{": depth += 1
        elif kind == "p" and t in ")]}": depth -= 1
        elif kind == "p" and t == ";" and depth == 0: return toks, 0, "no initializer before `;`"
        elif kind == "p" and t == "=" and depth == 0:
            if k + 1 < len(toks) and toks[k + 1][1] in ("=", ">") and toks[k + 1][2] == pos + 1: k += 2; continue
            break
        k += 1
    if k + 1 >= len(toks) or toks[k + 1][1] != "[": return toks, 0, "the initializer is not an array literal: `%s`" % text[toks[min(k + 1, len(toks) - 1)][2]:][:40].split("\n")[0] if toks else "empty"
    return toks, k + 2, None
def snippet(toks, k):   # the first few tokens of what the scan met and could not count
    return " ".join(x[1] for x in toks[k:k + 6])
MUTATORS = r"(?:push|unshift|splice|pop|shift|sort|reverse|fill|copyWithin)"
def tail_ok(src, name, toks, k, count):
    """(count, error) once the list's closing `]` is found at toks[k]: what follows it up to the `;` may only be `as <type>` or `satisfies <type>` (no call, no `||`, no `.concat(`: the
    list would hold more than the literal shows), and nothing else in the file may change the list (a `<name>.push(` or `<name>[i] =` or `<name> =` elsewhere) -- both fail closed."""
    j = k + 1
    if j < len(toks) and not (toks[j][0] == "p" and toks[j][1] == ";"):
        if not (toks[j][0] == "id" and toks[j][1] in ("as", "satisfies")): return None, "after the closing ] of the list: " + snippet(toks, j)
        while j < len(toks) and not (toks[j][0] == "p" and toks[j][1] == ";"):
            if toks[j][0] == "p" and toks[j][1] in "()": return None, "after the closing ] of the list: " + snippet(toks, j)
            j += 1
    if j >= len(toks): return None, "the declaration is not closed by `;`"
    text = blank_comments(src)
    for m in re.finditer(r"\b" + re.escape(name) + r"\s*(?:\.\s*" + MUTATORS + r"\s*\(|\.\s*length\s*=(?!=)|\[[^\]\n]*\]\s*=(?!=)|=(?![=>]))", text):
        if re.search(r"\bconst\s+$", text[:m.start()]): continue
        return None, "a later write to the list: " + text[m.start():m.start() + 30].split("\n")[0]
    return count, None
def entries(src, name):
    """(count, error) of the top-level object literals of `export const <name>...= [ ... ]`, whatever their layout; (None, None): no such declaration. The text is read ONCE and
    only to WARN EARLY: the run-time pin (the browser tier's config, validateKnownFailures) is the proof, so anything this scan cannot count FAILS CLOSED. Comments are blanked
    first (a commented-out entry, or a header comment naming the array, is nothing); strings and regex literals are skipped whole. At depth 1 of the array only `{...}`
    object literals separated by commas are accepted: a call, a spread, an identifier or a parenthesised expression is an error naming what was found."""
    toks, k, err = declaration(src, name)
    if toks is None: return None, None
    if err is not None: return None, err
    count, n, want_elem = 0, len(toks), True
    while k < n:
        kind, t, pos = toks[k]
        if kind == "p" and t == "]": return tail_ok(src, name, toks, k, count)
        if want_elem:
            if not (kind == "p" and t == "{"):
                return None, snippet(toks, k)
            depth = 0
            while k < n:
                kind, t, pos = toks[k]
                if kind == "p" and t in "([{": depth += 1
                elif kind == "p" and t in ")]}":
                    depth -= 1
                    if depth == 0: break
                k += 1
            count, want_elem, k = count + 1, False, k + 1
        else:
            if not (kind == "p" and t == ","):
                return None, snippet(toks, k)
            want_elem, k = True, k + 1
    return None, "the array is not closed"
def pin_of(src, name):
    """The integer after `export const <name> =` (None: no declaration; the string `bad`: it is not a plain integer literal)."""
    text = blank_comments(src)
    m = re.search(r"(?m)^export\s+const\s+" + re.escape(name) + r"\s*=\s*(\S[^;\n]*?)\s*;?\s*$", text)
    if not m: return None
    return int(m.group(1)) if re.fullmatch(r"[0-9]+", m.group(1)) else "bad"
CANNOT = "cannot count the %s from its text (found `%s` at depth 1): the run-time pin is the proof: write entries as object literals or update this scanner"
if len(sys.argv) == 4 and sys.argv[1] == "--entries":   # --entries <name> <file>: print the number of entries (-1: no such array, "ERR <what was found>": cannot count)
    f, e = entries(open(sys.argv[3], encoding="utf-8").read(), sys.argv[2])
    print("ERR " + e if e is not None else -1 if f is None else f); sys.exit(0)
if len(sys.argv) == 4 and sys.argv[1] == "--pin":   # --pin <name> <file>
    print(pin_of(open(sys.argv[3], encoding="utf-8").read(), sys.argv[2])); sys.exit(0)
gal, web, rows_dir, modjson, root_ws, pin, pinned_kf, pinned_exc = sys.argv[1:9]
pinned_kf, pinned_exc = int(pinned_kf), int(pinned_exc)
out = []
def say(ok, msg): out.append(("ok   " if ok else "FAIL ") + msg)
def read(base, rel):
    try: return open(os.path.join(base, rel), encoding="utf-8").read()
    except OSError: return ""
def raw(base, rel):
    try: return open(os.path.join(base, rel), "rb").read()
    except OSError: return None
LINE_C = re.compile(r"(?m)(^|\s)//[^\n]*")
BLOCK_C = re.compile(r"(?ms)^\s*/\*.*?\*/")   # a block comment starts a line: a glob such as '**/*.x' inside a string is not one
def strip_comments(s): return BLOCK_C.sub("", LINE_C.sub(lambda m: m.group(1), s))

# 1. drift: the shared support files and the runner image are byte copies of the web app's
SHARED = ["a11y.ts", "a11y-policy.ts", "overflow.ts", "guard-policy.ts", "guard-reporter.ts", "preflight.ts"]
for f in SHARED:
    a, b = raw(gal, "e2e/support/" + f), raw(web, "e2e/support/" + f)
    say(a is not None and a == b, "support file %s is byte-identical to the web app's (a difference means the copies drifted: port the change to BOTH until the shared package exists)" % f)
a, b = raw(gal, "e2e/runner-image"), raw(web, "e2e/runner-image")
say(a is not None and a == b, "e2e/runner-image is byte-identical to the web app's (one image for the whole workspace)")
img = (a or b"").decode("utf-8", "replace")
RX = r"[a-z0-9]+(?:[.-][a-z0-9]+)*(?::[0-9]{1,5})?(?:/[a-z0-9]+(?:[._-][a-z0-9]+)*)+:[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}@sha256:[0-9a-f]{64}"
say(re.fullmatch(RX + r"\n?", img) is not None and img.count("\n") <= 1, "e2e/runner-image is ONE line, an image reference pinned by tag and digest")

# 2. the fixture: its guard part cannot be byte-identical (the web file also carries the fake-API fixture), so the WEB file's hash is pinned
wf = raw(web, "e2e/support/fixtures.ts")
got = hashlib.sha256(wf).hexdigest() if wf is not None else "(missing)"
say(got == pin, "the web app's e2e/support/fixtures.ts hash is the pinned one%s" % ("" if got == pin else " (now %s): the web fixture's guard changed: port the change to apps/gallery/e2e/support/fixtures.ts, THEN update web_fixtures_sha in this suite" % got[:12]))
gf = read(gal, "e2e/support/fixtures.ts")
need = ["GUARD_ANNOTATION", "guardBrowser", "browserGuardArmed", "weberror", "assertNoOverflow", "assertAccessible", "judgeStale: true", "judgeStale: false, skipBlank: true", "waitFor({ state: 'attached'", "skips are not allowed", "not.toEqual([])", "{ auto: true }", "foreign"]
miss = [n for n in need if n not in gf]
say(not miss, "the gallery fixture keeps the web fixture's guard (annotation handshake, browser guard, console/page-error/request guards, final-state check, auto fixture)" + ("" if not miss else ": missing " + ", ".join(miss)))

# 3. the unit's manifest
try: pj = json.loads(read(gal, "package.json"))
except ValueError: pj = {}
sc = pj.get("scripts", {})
say(pj.get("name") == "@ds-scope/gallery" and pj.get("private") is True and pj.get("type") == "module", "package.json: @ds-scope/gallery, private, ESM")
say(sc.get("typecheck") == "tsc -p tsconfig.json" and sc.get("test") == "vitest run" and sc.get("e2e") == "tsc -p e2e/tsconfig.json && playwright test" and sc.get("e2e:prepare") == "pnpm --filter @ds-scope/theme run build", "package.json scripts: typecheck, test (a real unit test run), e2e (type check then the runner) and e2e:prepare (the theme stylesheet), exactly as the root's browser-tier contract wants them")
cat = {}
for l in read(root_ws, "pnpm-workspace.yaml").splitlines():
    m = re.match(r'^  "?([^":]+)"?: *(\S+)\s*$', l)
    if m: cat[m.group(1)] = m.group(2)
deps = {}
for f in ("dependencies", "devDependencies", "peerDependencies"): deps.update(pj.get(f, {}))
bad = [k + "=" + v for k, v in deps.items() if v not in ("catalog:", "workspace:*")]
nocat = [k for k, v in deps.items() if v == "catalog:" and k not in cat]
say(deps and not bad and not nocat, "every dependency is catalog: (each in the root catalog) or workspace:*" + ("" if not (bad or nocat) else ": " + ", ".join(bad + nocat)))
say(set(deps) >= {"@playwright/test", "@axe-core/playwright", "vite", "vitest", "react", "react-dom", "@ds-scope/ui", "@ds-scope/theme"}, "the dependencies the tier needs are declared (runner, scanner, bundler, unit test runner, react, the ui and theme packages)")
try: mj = json.load(open(modjson))
except (OSError, ValueError): mj = {}
units = {u.get("id"): u for u in mj.get("units", [])}
g = units.get("gallery", {})
say(g.get("kind") == "app" and g.get("language") == "ts" and g.get("path") == "apps/gallery", "design-system/module.json declares the unit gallery: kind app, language ts, path apps/gallery")
say(mj.get("placement", {}).get("apps/**") == "root" and mj.get("placement", {}).get("packages/**") == "root", "design-system/module.json places apps/** and packages/** at the repository root")

# 4. rows are discovered, never listed: the glob covers every rows file of the package
disc = read(gal, "src/discover.ts")
globs = re.findall(r"import\.meta\.glob(?:<[^>]*>)?\(\s*'([^']+)'", disc)
say(globs == ["../../../packages/ui/test/rows/*.rows.tsx"], "src/discover.ts takes rows with ONE glob of packages/ui/test/rows/*.rows.tsx" + ("" if globs == ["../../../packages/ui/test/rows/*.rows.tsx"] else " (found %r)" % globs))
say(not re.search(r"from\s+'[^']*\.rows(\.tsx)?'", disc + read(gal, "src/main.tsx")), "no rows file is imported by name (a component added to the package appears with no edit here)")
files = sorted(os.listdir(rows_dir)) if os.path.isdir(rows_dir) else []
patt = (globs[0].rsplit("/", 1)[1] if globs else "*.rows.tsx")
rowsfiles = [f for f in files if ".rows." in f or f.endswith("rows.tsx") or f.endswith("rows.ts")]
unmatched = [f for f in rowsfiles if not fnmatch.fnmatchcase(f, patt)]
say(len(rowsfiles) >= 4 and not unmatched, "every rows file of the package (%d found) is matched by the glob%s" % (len(rowsfiles), "" if not unmatched else ": the gallery would NOT render " + ", ".join(unmatched)))
mp = read(gal, "e2e/index.spec.ts")
say("readdirSync(ROWS_DIR)" in mp and "contributes no row" in mp, "the index spec compares the package's rows files with the manifest (a rows file that contributes no row fails the tier)")

# 5. ports and projects
def consts(base):
    s = strip_comments(read(base, "e2e/support/constants.ts"))
    return {k: int(v) for k, v in re.findall(r"export const (APP_PORT|API_PORT|NOKEY_PORT) = (\d+);", s)}
gp, wp = consts(gal), consts(web)
say(len(gp) == 3 and len(wp) == 3 and not (set(gp.values()) & set(wp.values())), "the gallery's three ports %s do not collide with the web app's %s" % (sorted(gp.values()), sorted(wp.values())))
cst = strip_comments(read(gal, "e2e/support/constants.ts"))
# DELIBERATE PIN, the ONE other list of the four project names (every other check derives them from the table): it states the viewport and scheme each class is meant to have, which the table alone cannot vouch for.
projs = re.findall(r"\{ name: '([a-z-]+)', width: (\d+), scheme: '(light|dark)' \}", cst)
say(projs == [("narrow", "360", "light"), ("medium", "768", "light"), ("wide", "1280", "light"), ("narrow-dark", "360", "dark")], "four projects: narrow 360, medium 768, wide 1280 (light) and narrow-dark 360 (dark)")

# 6. the runner configuration keeps its policy
cfg = strip_comments(read(gal, "playwright.config.ts"))
say("forbidOnly: true" in cfg and "retries: 0" in cfg and "failOnFlakyTests: true" in cfg, "playwright.config.ts: forbidOnly, retries 0, failOnFlakyTests")
say(cfg.count("reuseExistingServer: false") == 1 and "reuseExistingServer: true" not in cfg, "playwright.config.ts: the one server is never reused (a stale build is never the thing under test)")
say("guard-reporter.ts" in cfg and "preflight.ts" in cfg and "scripts/manifest.ts" in cfg and re.search(r"^\s*globalTimeout,", cfg, re.M) is not None, "playwright.config.ts: runs the shared pre-flight, writes the row manifest, keeps the guard reporter and a global time bound")
# The runner configuration's `projects` must be EXACTLY the mapping of the one table and nothing else: CI runs one job per line of e2e/shards, so a project the config adds on the side (a leading entry, a spread, `.concat`, a later push, a second
# `projects` key, a second table, an override of the built config) would run in no shard. The rule pins ONLY what that is about, on the comment-stripped, whitespace-normalised text: (a) exactly ONE import statement mentions PROJECT_DEFS and it is the
# pinned line from ./e2e/support/constants.ts (an import from another file, an alias, a second binding are refused); (b) PROJECT_DEFS then occurs exactly once more, as the head of the pinned `projects:` expression (a local const, a destructuring or a
# re-declaration would add an occurrence); (c) the `projects:` expression is exactly the pinned mapping, once; (d) outside it the file does not mention `projects`, a `name:` entry, a spread, push/concat, Object.assign/defineProperty, an assignment to
# a `.projects` property; (e) there is exactly one `defineConfig(` call and it is the expression of the default export itself (`export default defineConfig({`), so no identifier is exported and nothing can modify the built config. Other options
# (`use:` entries, a reporter, `expect:`) are none of this rule's business and stay free.
cfgn = re.sub(r"\s+", " ", cfg)
IMPORT_PIN = "import { APP_ORIGIN, APP_PORT, HOST, PROJECT_DEFS, SPEC_PROJECTS } from './e2e/support/constants.ts';"
PROJECTS_PIN = re.sub(r"\s+", " ", r"""projects: PROJECT_DEFS.map(({ name, width, scheme }) => ({ name, use: { browserName: 'chromium' as const, viewport: { width, height: 800 }, colorScheme: scheme }, testIgnore: Object.entries(SPEC_PROJECTS) .filter(([, projects]) => !(projects as readonly string[]).includes(name)) .map(([file]) => `**/${file}`), })),""")
proj_bad = []
imps = [i for i in re.findall(r"\bimport\b[^;]*;", cfgn) if "PROJECT_DEFS" in i]
if imps != [IMPORT_PIN]: proj_bad.append("PROJECT_DEFS is bound by %d import statement(s) %s, not by exactly the one pinned line `%s` (it must come from ./e2e/support/constants.ts, once, unaliased)" % (len(imps), imps if imps else "[]", IMPORT_PIN))
body_n = cfgn.replace(IMPORT_PIN, " ")
if not [i for i in imps if i != IMPORT_PIN] and body_n.count("PROJECT_DEFS") != 2: proj_bad.append("PROJECT_DEFS occurs %d times outside the import, not twice (the `names` list of the time limit and the head of the pinned projects expression): a shadowing declaration, a destructuring or a second use" % body_n.count("PROJECT_DEFS"))
if cfgn.count(PROJECTS_PIN) != 1: proj_bad.append("the `projects:` expression differs from the one pinned mapping of PROJECT_DEFS (found %d times)" % cfgn.count(PROJECTS_PIN))
proj_rest = cfgn.replace(PROJECTS_PIN, " ")
if cfgn.count(PROJECTS_PIN) == 1:
    if re.search(r"\bprojects\b", proj_rest): proj_bad.append("`projects` is mentioned outside the pinned expression")
    if re.search(r"\bname\s*:", proj_rest): proj_bad.append("a `name:` entry outside the pinned expression")
    if "..." in proj_rest: proj_bad.append("a spread outside the pinned expression")
    if re.search(r"\.(push|concat|unshift|splice)\s*\(", proj_rest): proj_bad.append("a push/concat outside the pinned expression")
if re.search(r"\bObject\s*\.\s*(assign|defineProperty|defineProperties|setPrototypeOf)\b", cfgn): proj_bad.append("Object.assign/defineProperty on a value (the built config could be overridden after defineConfig)")
if re.search(r"\.\s*projects\s*=(?!=)|\[\s*['\"]projects['\"]\s*\]\s*=(?!=)", cfgn): proj_bad.append("an assignment to a `.projects` property")
if cfgn.count("defineConfig(") != 1 or cfgn.count("export default defineConfig({") != 1: proj_bad.append("not exactly one `defineConfig(` call written as the default export `export default defineConfig({` (found %d calls, %d such exports; a default export that is an identifier is refused)" % (cfgn.count("defineConfig("), cfgn.count("export default defineConfig({")))
if len(re.findall(r"\bexport\s+default\b", cfgn)) != 1: proj_bad.append("not exactly one `export default`")
say(not proj_bad and "SPEC_PROJECTS" in cfg, "playwright.config.ts: projects are EXACTLY the mapping of constants.ts PROJECT_DEFS and nothing else (a project added on the side would run in no CI shard)" + ("" if not proj_bad else ": " + "; ".join(proj_bad)))
say("planFor(readManifest().length, names, SPEC_PROJECTS, process.argv.slice(2), process.env['E2E_GLOBAL_TIMEOUT_MS'], process.env['PWDEBUG'])" in cfg and "globalTimeout = plan.ms;" in cfg and "applied-limit.json" in cfg and "workers: WORKERS" in cfg and not re.search(r"\b\d[\d_]{4,}\b", cfg.split("export default defineConfig")[0].split("globalTimeout = CEILING_MS")[0].split("timeout: 60_000")[-1]), "playwright.config.ts: the time limit is DERIVED from the test count (planFor: the selected projects, workers and repeats are counted, the environment may only lower it), the applied limit is written to applied-limit.json, and the workers come from the same module; no fixed number of ms stands in for it")

# 7. specs: none focused or skipped, all through the shared fixture, every SPEC_PROJECTS entry is a real spec and every spec runs somewhere
specs = sorted(f for f in os.listdir(os.path.join(gal, "e2e")) if f.endswith(".spec.ts")) if os.path.isdir(os.path.join(gal, "e2e")) else []
probs = []
for f in specs:
    s = strip_comments(read(gal, "e2e/" + f))
    if re.search(r"\.(only|skip|fixme|fail)\s*\(|\.describe\.(only|skip)|test\.slow", s): probs.append(f + " is focused, skipped or marked")
    if re.search(r"from\s*['\"](@playwright/test|playwright|playwright-core)", s): probs.append(f + " imports the runner directly")
    if "./support/fixtures.ts" not in s: probs.append(f + " does not import the shared fixture")
    if "settled(" not in s: probs.append(f + " never calls settled")
say(len(specs) >= 5 and not probs, "%d specs, none focused or skipped, each through the shared fixture and each calling settled%s" % (len(specs), "" if not probs else ": " + "; ".join(probs)))
import subprocess
def union(*a):
    r = subprocess.run([sys.executable, "-I", "-B", os.environ["TIER_UNION"], "--constants=" + os.path.join(gal, "e2e/support/constants.ts"), *a], capture_output=True, text=True)
    return r.returncode, (r.stdout + r.stderr).strip()
rc, o = union("--files", os.path.join(gal, "e2e"))
say(rc == 0, "the ONE spec table (constants.ts SPEC_TABLE_JSON, parsed by a strict rule) has a key for every spec file of e2e/ and no other, each naming real projects: " + o)
rc, o = union("--specs-json")
say(rc == 0 and json.loads(o).get("rows.spec.ts", {}).get("projects") == "all", "rows.spec.ts (every row, every project) is not restricted in the table")
tlsrc = read(gal, "e2e/support/time-limit.ts")
say("SPEC_SHAPE" not in tlsrc and "import { SPEC_TABLE } from './constants.ts'" in tlsrc, "time-limit.ts keeps no table of the specs of its own: its count of tests reads the one table (constants.ts SPEC_TABLE)")
say("GALLERY_TIER_SHARDED=1" in tlsrc and "playwright test --project=<name>" in tlsrc and "the monorepo's CI must run this tier per project" in tlsrc, "time-limit.ts: the refusal says HOW to shard (the suite's GALLERY_TIER_SHARDED=1, the runner's --project=<name> once per project) and that the monorepo's CI must run this tier per project")
pf_i = tlsrc.find("export function planFor")
pf_body = tlsrc[pf_i:] if pf_i >= 0 else ""
say(pf_i >= 0 and "scan.options.some((o) => o.name === '--list')" in tlsrc and pf_body.find("if (sel.listOnly) {") >= 0 and pf_body.find("mode: 'listing'") > pf_body.find("if (sel.listOnly) {") and pf_body.find("if (sel.listOnly) {") < pf_body.find("limitFor(tests, envMs)"), "time-limit.ts names a listing (--list) as its own mode: planFor answers it (mode listing, the ceiling) BEFORE it derives a limit, so the sharded live run lists the whole tier with a plain `playwright test --list`, which is never refused past the ceiling (the logic is held by test/time-limit.test.ts and its mutants; this is the cheap pointer to where the decision lives)")
want = {"rows.spec.ts", "focus.spec.ts", "rtl.spec.ts", "media.spec.ts", "index.spec.ts"}
say(want <= set(specs), "the specs exist: rows (every row, every project: state check, containment, target size), focus ring, right-to-left, media (forced colours, reduced motion) and index")
rs = strip_comments(read(gal, "e2e/rows.spec.ts"))
say("judgeContainment(await held(page))" in rs and "judgeTargets(targets)" in rs and "clickTargets(page)" in rs and "'containment'" in rs and "'target-size'" in rs and ".filter(" not in rs and "includes(row.component" not in rs, "rows.spec.ts runs the containment and the target-size checks on EVERY row (what the row renders decides which has controls: no filter, no list of component names)")

# 8. pinned list sizes
kf_src, kf_name = read(gal, "e2e/support/known-failures.ts"), "KNOWN_FAILURES"
n_kf, kf_err = entries(kf_src, kf_name)
pin_kf = pin_of(kf_src, "KNOWN_FAILURES_PINNED")
if n_kf is None:
    say(False, ("the known-failure list: " + CANNOT % ("known-failure list", kf_err)) if kf_err is not None else "known-failures.ts has no `export const KNOWN_FAILURES` declaration outside comments")
elif pin_kf is None or pin_kf == "bad":
    say(False, "cannot read KNOWN_FAILURES_PINNED from known-failures.ts as a plain integer literal (`export const KNOWN_FAILURES_PINNED = <digits>;`): the run-time pin is the proof, and the pin must be readable here too")
else:
    say(n_kf == pin_kf == pinned_kf, "the known-failure list has the pinned %d entries (it has %d; KNOWN_FAILURES_PINNED says %d): adding one is a deliberate edit of the list, of that pin and of this suite, and a fixed component deletes its entry. An early warning only: the browser tier's config proves it on the value at run time" % (pinned_kf, n_kf, pin_kf))
n_exc, exc_err = entries(read(gal, "e2e/support/a11y-policy.ts"), "EXCEPTIONS")
if n_exc is None: say(False, ("the accessibility exception table: " + CANNOT % ("exception table", exc_err)) if exc_err is not None else "a11y-policy.ts has no `export const EXCEPTIONS` declaration outside comments")
else: say(n_exc == pinned_exc, "the accessibility exception table has the pinned %d entries (it has %d)" % (pinned_exc, n_exc))

# 8b. the rows-support plugin: refuses test-tree imports at resolve time, checks the built bundle, stubs the one inert helper
stub = strip_comments(read(gal, "rows-support-stub.ts"))
say(stub.count("this.error(") >= 3 and "async resolveId" in stub and "async transform(" in stub and "generateBundle(" in stub and "declareCallbacks = () => (names) => names" in stub, "rows-support-stub.ts: the resolve step refuses a test-tree import (this.error), the stubbed helper is taken by a named import only, the bundle check fails a build holding test tooling, and the one inert helper is stubbed")
say(os.path.isfile(os.path.join(gal, "test/bundle.test.ts")), "a unit test builds the gallery bundle and refuses a test runner, a testing library or a test-tree helper in it (test/bundle.test.ts)")

# 9. README
rd = read(os.path.dirname(modjson), "README.md")
sec = re.search(r"^## Gallery \(`apps/gallery`\)\n(.*?)(?=^## |\Z)", rd, re.S | re.M)
body = sec.group(1) if sec else ""
needs = ["e2e:prepare", "run e2e", "Known failures", "Not proven", "known-failures.ts", "?c=<Component>&row=", "GALLERY_LIVE=1", "ds-gallery-selftest.sh", "design-system alone", "not judged"]
miss = [n for n in needs if n not in body]
say(sec is not None and not miss, "design-system README has its '## Gallery' section with what it is, how to run it, the known-failure list and what is not proven" + ("" if not miss else ": missing " + ", ".join(miss)))
tlp = re.search(r"^The time limit\. .*$", rd, re.M)
tl_prose = re.sub(r"`[^`]*`", "", tlp.group(0)) if tlp else ""
tl_digits = re.findall(r"[0-9]+(?:[.,][0-9]+)?", tl_prose)
# a code span may hold identifiers, paths and flags (`e2e/support`, `--project=<name>`), never a derived figure: no span of digits alone, and none with a number and a unit or a count (`931 tests`, `612 s`)
tl_spans = re.findall(r"`([^`]*)`", tlp.group(0)) if tlp else []
tl_code_bad = [sp for sp in tl_spans if re.fullmatch(r"[0-9][0-9_.,\s]*", sp.strip()) or re.search(r"\b[0-9]+(?:\.[0-9]+)?\s*(?:s|ms|tests?|rows?|px)\b", sp)]
tl_digits += tl_code_bad
say(tlp is not None and not tl_digits and "HEADROOM" in tlp.group(0) and "applied-limit.json" in tlp.group(0), "design-system README: the 'The time limit.' paragraph restates no derived number (no digit outside code, and no figure inside a code span either: a number in prose is checked by nothing) and says where they are printed (the HEADROOM line, applied-limit.json)" + ("" if not tl_digits else ": digits " + ", ".join(tl_digits[:4])))
# 9b. e2e/shards: the OPT-IN file the monorepo's CI reads (one CI job per line, `pnpm run e2e "--project=<name>"`). CI cannot see this unit's test set, so THIS rule is the unit's duty: the lines are EXACTLY the projects of the
# one table (PROJECT_DEFS in constants.ts: no missing project, no stranger, no duplicate), so a project outside the file cannot silently stop running in CI. The grammar is the root's, re-implemented small and local (this module stands alone).
def shards_problems(path):
    if os.path.islink(path) or os.path.islink(os.path.dirname(path)) or os.path.islink(os.path.dirname(os.path.dirname(path))): return ["the file, its directory e2e or the unit directory apps/gallery is a symlink (the root refuses a symlink anywhere on the path of the shards file; this local check covers three levels only: the file, e2e and apps/gallery; links above the unit directory are the root's to refuse)"], []
    try: data = open(path, "rb").read()
    except OSError: return ["the file is missing (a tier with no shards file is run as one piece by CI: the unit declares its shards)"], []
    probs = []
    if any(b > 127 for b in data): probs.append("not ASCII")
    if b"\r" in data: probs.append("a CR (CRLF line ends)")
    if not data.endswith(b"\n"): probs.append("no final newline")
    lines = data.decode("ascii", "replace").split("\n")
    if lines and lines[-1] == "": lines = lines[:-1]
    seen = {}
    for n, l in enumerate(lines, 1):
        if l == "": probs.append("line %d is blank" % n)
        elif not re.fullmatch(r"[a-z0-9][a-z0-9-]*", l) or len(l) > 40: probs.append("line %d (%r) is not a shard name: [a-z0-9][a-z0-9-]*, at most 40 characters, no comment" % (n, l[:42]))
        elif l in seen: probs.append("line %d repeats %r (first on line %d): a shard runs once" % (n, l, seen[l]))
        else: seen[l] = n
    if not 2 <= len(lines) <= 8: probs.append("%d lines: 2 to 8 are allowed" % len(lines))
    return probs, lines
sh_probs, sh_lines = shards_problems(os.path.join(gal, "e2e", "shards"))
say(not sh_probs, "e2e/shards follows the root's grammar (one name per line, [a-z0-9][a-z0-9-]*, at most 40 characters, 2 to 8 lines, ASCII, no blank line, comment, duplicate or CRLF, a final newline)" + ("" if not sh_probs else ": " + "; ".join(sh_probs)))
rc, o = union("--projects")
table_projects = o.split() if rc == 0 else []
sh_missing = [p for p in table_projects if p not in sh_lines]
sh_strange = [p for p in dict.fromkeys(sh_lines) if p not in table_projects]
say(rc == 0 and table_projects and not sh_missing and not sh_strange and len(sh_lines) == len(set(sh_lines)), "e2e/shards names exactly the projects of the one table (constants.ts PROJECT_DEFS: " + ", ".join(table_projects) + "): none missing, no stranger, no duplicate" + ("" if not (sh_missing or sh_strange) else ": missing " + (", ".join(sh_missing) or "none") + "; stranger " + (", ".join(sh_strange) or "none")))
pr_src = read(gal, "e2e/support/probes.ts")
ni = re.search(r"export function notInline.*?\n}\n", pr_src, re.S)
ni = ni.group(0) if ni else ""
inline_ok = all(x in ni for x in ["!f.anchor", "f.display !== 'inline'", "!f.drawsText", "!f.sentence"]) and "SC 2.5.8" in pr_src and "INLINE_FLOOR" in pr_src and not re.search(r"classList|className|class=", pr_src[pr_src.find("export async function clickTargets"):pr_src.find("export function judgeTargets")]) and "SC 2.5.8" in body and "Inline: the target is in a sentence" in body
say(inline_ok, "the inline exception of the target-size check (WCAG 2.2 SC 2.5.8, cited in probes.ts and the README) tests the four conditions (an anchor with an href, display inline, drawn text of its own, drawn text of non-target around it) from the rendered page, with a floor, and reads no class name")

# 10. no product name in code comments or README prose
BRAND = re.compile(r"\b(playwright|axe|axe-core|chromium|chrome|vite|vitest|react|storybook|firefox|webkit|safari|jest|cypress|lighthouse)\b", re.I)
hits = []
copied = {"e2e/support/" + f for f in SHARED}
for dp, dn, fn in os.walk(gal):
    dn[:] = [d for d in dn if d not in ("node_modules", ".e2e-out", ".e2e-report", "dist", "test-results")]
    for f in fn:
        rel = os.path.relpath(os.path.join(dp, f), gal)
        if rel in copied or not f.endswith((".ts", ".tsx", ".css", ".html")): continue
        s = read(gal, rel)
        comments = [m.group(0) for m in BLOCK_C.finditer(s)] + [m.group(0) for m in LINE_C.finditer(s)] + re.findall(r"<!--.*?-->", s, re.S)
        for c in comments:
            mm = BRAND.search(c)
            if mm: hits.append("%s: %r" % (rel, mm.group(0)))
prose = re.sub(r"```.*?```", "", body, flags=re.S)
prose = re.sub(r"`[^`]*`", "", prose)
mm = BRAND.search(prose)
if mm: hits.append("README gallery section: %r" % mm.group(0))
say(not hits, "no product name in a code comment of the gallery (the byte copies excepted) or in the README section's prose" + ("" if not hits else ": " + "; ".join(hits[:4])))
print("\n".join(out))
PY

ui_rows="$ds_mod/packages/ui/test/rows"
run_checker() { # <gallery> <web> <rows dir> <module.json> <root dir>
  python3 -I -B "$checker" "$1" "$2" "$3" "$4" "$5" "$web_fixtures_sha" "$pinned_known_failures" "$pinned_exceptions" 2>&1
}
out="$(run_checker "$gal" "$web" "$ui_rows" "$ds_mod/module.json" "$root_mod")"
report "$out"
[[ -n "$out" ]] || fail "the hermetic checker printed nothing"

# ---- the external anchors occur exactly once (a package change that moves one turns this red NOW, not in a live run)
anchor_script="$tmp/anchors.py"
cat >"$anchor_script" <<'PYA'
import os, sys
root, listing = sys.argv[1:3]
parts = open(listing, "rb").read().decode("utf-8").split("\0")
pairs = list(zip(parts[0::2], parts[1::2]))
bad = []
for f, text in pairs:
    try: n = open(os.path.join(root, f), encoding="utf-8").read().count(text)
    except OSError: n = -1
    if n != 1:
        bad.append("FAIL external anchor in %s (%s): %s: the component package moved this text: update the anchor in scripts/tests/ds-gallery-selftest.sh (EXTERNAL ANCHORS block)" % (f, repr(text[:48]), "the file is missing" if n < 0 else "it occurs %d times, not once" % n))
print("\n".join(bad) if bad else "ok   all %d external anchors (the text the live mutants edit outside the gallery) occur exactly once in the component package's current tree" % len(pairs))
PYA
write_anchors() { # <file>: the anchor table as a NUL-separated file, text pairs
  local i; : >"$1"
  for i in "${!ANCHOR_FILES[@]}"; do printf '%s\0%s\0' "${ANCHOR_FILES[$i]}" "${ANCHOR_TEXTS[$i]}" >>"$1"; done
}
check_anchors() { python3 -I -B "$anchor_script" "$1" "$2" 2>&1; }
write_anchors "$tmp/anchors.bin"
c="$(check_anchors "$ds_mod" "$tmp/anchors.bin")"
report "$c"
if grep -q '^ok' <<<"$c"; then
  saved_texts=("${ANCHOR_TEXTS[@]}")
  ANCHOR_TEXTS[2]="${saved_texts[2]}ABSENT"; write_anchors "$tmp/anchors-absent.bin"
  c="$(check_anchors "$ds_mod" "$tmp/anchors-absent.bin")"
  if grep -E "^FAIL external anchor in .* it occurs 0 times.*the component package moved this text: update the anchor in scripts/tests/ds-gallery-selftest.sh" <<<"$c" >/dev/null; then pass "mutation: an anchor changed to text that is absent: the anchor check is RED ($(head -n 1 <<<"$c" | cut -c1-110)); control GREEN above"
  else fail "mutation: an absent anchor was not caught" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
  ANCHOR_TEXTS[2]="ds-"; write_anchors "$tmp/anchors-twice.bin"
  c="$(check_anchors "$ds_mod" "$tmp/anchors-twice.bin")"
  if grep -E "^FAIL external anchor in .*it occurs [2-9][0-9]* times, not once" <<<"$c" >/dev/null; then pass "mutation: an anchor that occurs more than once: the anchor check is RED ($(head -n 1 <<<"$c" | cut -c1-110)); control GREEN above"
  else fail "mutation: an ambiguous anchor was not caught" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
  ANCHOR_TEXTS=("${saved_texts[@]}")
fi

patch() { # <file> <old> <new>: fails when the text is absent (a patch that changes nothing is a failure)
  python3 -I -B - "$1" "$2" "$3" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if old not in s: sys.exit(1)
open(p, "w").write(s.replace(old, new, 1))
PY
}
patch1() { # <file> <old> <new>: like patch, the anchor occurs EXACTLY once in the file it edits; in the live section (WS set) the file must lie inside the scratch workspace, a file outside the gallery needs a (file, anchor) pair DECLARED in the EXTERNAL ANCHORS block, and the file changed is appended to the mutant's write log
  WS="${ws:-}" WLOG="${wlog:-}" ANCHORS="${tmp}/anchors.bin" python3 -I -B - "$1" "$2" "$3" <<'PY'
import os, sys
p, old, new = sys.argv[1:4]
ws, wlog, tab = os.environ["WS"], os.environ["WLOG"], os.environ["ANCHORS"]
rel = None
if ws:
    rel = os.path.relpath(os.path.realpath(p), os.path.realpath(ws))
    if rel.startswith(".."):
        print("patch1 refused: %s lies outside the scratch workspace" % p, file=sys.stderr); sys.exit(1)
    if rel != "apps/gallery" and not rel.startswith("apps/gallery/"):
        parts = open(tab, "rb").read().decode("utf-8").split("\0")
        if (rel, old) not in set(zip(parts[0::2], parts[1::2])):
            print("patch1 refused: (%s, %r) is not a declared pair of the EXTERNAL ANCHORS block: declare the anchor there and use it" % (rel, old[:40]), file=sys.stderr); sys.exit(1)
s = open(p).read()
if s.count(old) != 1:
    print("patch1 refused: the anchor occurs %d times in %s, not once" % (s.count(old), p), file=sys.stderr); sys.exit(1)
open(p, "w").write(s.replace(old, new, 1))
if wlog:
    with open(wlog, "a") as f: f.write(rel + "\n")
PY
}
gpatch() { # <file> <old> <new>: the gallery-local mutant helper (live section): the file must lie under "$g/" (the scratch copy of the gallery), the anchor occurs exactly once
  [[ "$1" == "$g"/* && "$1" != *..* ]] && patch1 "$@"
}

tier_failed_titles() { # <tier output>: the titles of the failed tests, one per line, from the reporter's closing list (the lines under "N failed"), without the rule that pads them
  awk '/^  [0-9]+ failed$/ { on = 1; next } /^  [0-9]+ [a-z]/ { on = 0 } on && /^    \[/ { sub(/^    /, ""); sub(/ [─-]+$/, ""); print }' <<<"$1"
}
# What a RED tier says about itself. A tier that FINISHED prints the reporter's closing summary ("N passed", "N failed", ...) and reports every test the manifest expects; one that
# did not (a config the loader refused, a web server that never started, the global timeout, a crash) has no summary, or says "N did not run", or reports fewer tests than the
# manifest expects, and listing "0 failing tests" for it hides that. `tier_summary` sets t_passed t_failed t_skipped t_flaky t_dnr (counts from the closing lines, 0 when absent) and
# t_seen (1 when any closing count line was found); `tier_first_error` is the first line that reads as an error.
tier_summary() { # <tier output>
  t_passed=0; t_failed=0; t_skipped=0; t_flaky=0; t_dnr=0; t_seen=0
  local l n
  while IFS= read -r l; do
    if [[ "$l" =~ ^\ *([0-9]+)\ (passed|failed|skipped|flaky|did\ not\ run)(\ \(|$) ]]; then
      n="${BASH_REMATCH[1]}"; t_seen=1
      case "${BASH_REMATCH[2]}" in passed) t_passed=$n;; failed) t_failed=$n;; skipped) t_skipped=$n;; flaky) t_flaky=$n;; *) t_dnr=$n;; esac
    fi
  done <<<"$1"
}
tier_first_error() { # <tier output>: the line that says why the tier is red: a run-level line (timeout, web server, load failure) first, else the first line that reads as an error; empty when none
  local l pass
  for pass in 1 2; do
    while IFS= read -r l; do
      if [[ $pass -eq 1 ]] && is_runner_limit_line "$l" \
        || [[ $pass -eq 1 && ( "$l" =~ Timed\ out\ waiting\ [0-9]+ms\ from || "$l" =~ Process\ from\ config\.webServer || "$l" =~ Cannot\ find\ module || "$l" =~ ERR_[A-Z_]+ || "$l" =~ ELIFECYCLE ) ]] \
        || [[ $pass -eq 2 && ( "$l" =~ ^\ *(Error|[A-Za-z]*Error):\  || "$l" =~ error\ TS[0-9]+ || "$l" =~ [0-9]+\ did\ not\ run ) ]]; then
        l="${l#"${l%%[![:space:]]*}"}"; printf '%s' "${l:0:200}"; return 0
      fi
    done <<<"$1"
  done
}
tier_finished() { # <tier output> <expected test count>: 0 only when the reporter closed with its summary, nothing "did not run", and as many tests were reported as the manifest expects
  tier_summary "$1"
  [[ $t_seen -eq 1 && $t_dnr -eq 0 && $((t_passed + t_failed + t_skipped + t_flaky)) -ge $2 ]]
}
tier_failure_text() { # <tier output> <rc> <expected count> <saved log path> <titles listed>: the one FAIL line for a tier that was not green
  local out="$1" rc="$2" want="$3" log="$4" titles="$5" err ran reason extra
  err="$(tier_first_error "$out")"
  if tier_finished "$out" "$want"; then
    printf '%s' "rc=$rc want $want passed; $(grep -E ' passed| failed|skipped|flaky' <<<"$out" | head -n 3 | tr '\n' ' ' | head -c 300); $t_failed test(s) failed${titles:+ ($titles listed below)}${err:+; first error: $err}; full output saved to $log"
  else
    ran=$((t_passed + t_failed + t_flaky))
    if [[ $t_seen -eq 0 ]]; then ran="$(grep -Ec '^ +(✓|✘) +[0-9]+ ' <<<"$out" || true)"; fi
    if [[ -z "${out//[[:space:]]/}" ]]; then reason="no output at all (the tier died before printing anything)"
    elif [[ -n "$err" ]]; then reason="$err"
    elif [[ $t_dnr -gt 0 ]]; then reason="$t_dnr did not run"
    elif [[ $t_seen -eq 1 ]]; then reason="the closing summary reports only $((t_passed + t_failed + t_skipped + t_flaky)) tests"
    else reason="no closing summary (last line: $(grep -v '^[[:space:]]*$' <<<"$out" | tail -n 1 | head -c 120))"; fi
    extra=""; [[ $t_dnr -gt 0 ]] && extra="; $t_dnr did not run"; [[ $t_failed -gt 0 ]] && extra="$extra; $t_failed failed so far"
    printf '%s' "the tier did not finish: $reason; ran $ran of $want expected tests (rc=$rc$extra); full output saved to $log"
  fi
}
# the listing of failed tests is proven on a fixture shaped like the reporter's closing summary: the failed block only (not the skipped one), the padding rule removed; and a
# copy that no longer stops at the next block (it would list the skipped test too) is told apart from the real one
fx=$'\n  2 failed\n    [narrow] › e2e/a.spec.ts:1:1 › A: x ──────\n    [wide] › e2e/b.spec.ts:2:2 › B: y focus ring ───\n  1 skipped\n    [narrow] › e2e/c.spec.ts:3:3 › C: z ──\n  7 passed (3s)\n'
want_titles=$'[narrow] › e2e/a.spec.ts:1:1 › A: x\n[wide] › e2e/b.spec.ts:2:2 › B: y focus ring'
[[ "$(tier_failed_titles "$fx")" == "$want_titles" ]] && pass "the tier's failing test titles are listed from the reporter's summary (the failed block only, padding removed)" || fail "tier_failed_titles on a fixture" "$(tier_failed_titles "$fx" | head -c 200)"
mut_fn="$(declare -f tier_failed_titles | sed 's/ { on = 0 }//')"
[[ "$mut_fn" != "$(declare -f tier_failed_titles)" ]] && [[ "$(eval "$mut_fn"; tier_failed_titles "$fx")" != "$want_titles" ]] && pass "a title lister that does not stop at the next block lists the skipped test too: RED against the fixture (control above GREEN)" || fail "the title lister's mutant was not told apart from the real one"

# the failure text of a tier that was not green, on fixtures shaped like what Playwright prints: a normal failing summary; a config the loader refused (no summary); the global timeout
# (a summary with "N did not run"); a summary that reports fewer tests than the manifest expects; a crash with no output at all
fx_fail=$'  Error: expect(locator).toBeVisible() failed\n  2 failed\n    [narrow] › e2e/a.spec.ts:1:1 › A: x ──────\n    [wide] › e2e/b.spec.ts:2:2 › B: y ──\n  1 skipped\n    [narrow] › e2e/c.spec.ts:3:3 › C: z ──\n  70 passed (3s)\n'
fx_cfg=$'Error: Cannot find module \'@fixture/missing\'\nRequire stack:\n- /w/playwright.config.ts\n'
fx_timeout=$'  Error: expect(locator).toBeVisible() failed\n  ✓  1 [narrow] › e2e/a.spec.ts:1:1 › A: x (12ms)\n  ✓  2 [narrow] › e2e/a.spec.ts:2:1 › A: y (12ms)\nError: Timed out waiting 360s for the tier to run\n  3 failed\n    [narrow] › e2e/a.spec.ts:1:1 › A: x ──\n  2 skipped\n  5 did not run\n  40 passed (6.0m)\n'
fx_short=$'  10 passed (1s)\n'
tfx() { tier_failure_text "$1" "$2" "$3" "/log/tier.log" "$4"; }
tfx_check() { # <name> <text> <must match> <must not match>
  if [[ "$2" =~ $3 ]] && ! [[ "$2" =~ $4 ]]; then pass "the tier's failure text: $1: $(head -c 150 <<<"$2")"; else fail "the tier's failure text: $1" "$(head -c 300 <<<"$2")"; fi
}
tfx_check "a normal failing summary says N tests failed, with the first error and the titles count" "$(tfx "$fx_fail" 1 73 2)" "2 test\(s\) failed \(2 listed below\); first error: Error: expect\(locator\)\.toBeVisible\(\) failed; full output saved to /log/tier\.log" "did not finish"
tfx_check "a config refusal with no summary is a tier that did not finish, with the error line and 0 of N run" "$(tfx "$fx_cfg" 1 73 "")" "^the tier did not finish: Error: Cannot find module '@fixture/missing'; ran 0 of 73 expected tests \(rc=1\); full output saved to /log/tier\.log" "0 failing|test\(s\) failed"
tfx_check "a global timeout with N did not run names the timeout, the tests that ran and the ones that did not" "$(tfx "$fx_timeout" 1 45 3)" "^the tier did not finish: Error: Timed out waiting 360s for the tier to run; ran 43 of 45 expected tests \(rc=1; 5 did not run; 3 failed so far\)" "^rc=1 want"
tfx_check "a summary that reports fewer tests than the manifest expects did not finish" "$(tfx "$fx_short" 0 73 "")" "^the tier did not finish: the closing summary reports only 10 tests; ran 10 of 73 expected tests" "test\(s\) failed"
tfx_check "a crash with no output says so" "$(tfx "" 137 73 "")" "^the tier did not finish: no output at all \(the tier died before printing anything\); ran 0 of 73 expected tests \(rc=137\)" "0 failing"
# each clause of the finished test is pinned by a mutant: with it dropped, a fixture is called finished (its text no longer starts with "the tier did not finish")
tfx_mut() { # <name> <sed expression over tier_finished and tier_failure_text> <fixture> <rc> <want>
  local m1 m2 txt
  m1="$(declare -f tier_finished | sed "$2")"; m2="$(declare -f tier_failure_text)"
  [[ "$m1" != "$(declare -f tier_finished)" ]] || { fail "the failure-text mutant '$1' did not change the function"; return; }
  txt="$( eval "$m1"; eval "$m2"; tfx "$3" "$4" "$5" "" )"
  if [[ "$txt" != "the tier did not finish"* ]]; then pass "the failure-text mutant '$1' is RED: the fixture is called finished ($(head -c 70 <<<"$txt")...)"; else fail "the failure-text mutant '$1' was not told apart"; fi
}
tfx_mut "the count clause dropped" 's/ \&\& \$((t_passed + t_failed + t_skipped + t_flaky)) -ge \$2//' "$fx_short" 0 73
tfx_mut "the did-not-run clause dropped" 's/ \&\& \$t_dnr -eq 0//' "$fx_timeout" 1 45
tfx_mut "the summary-seen clause dropped, with an empty manifest count" 's/\$t_seen -eq 1 \&\& //; s/-ge \$2/-ge 0/' "$fx_cfg" 1 73

# ---- the sharded tier: the UNION of the pieces (one per browser project, or ONE piece for a whole run, each run under its own derived limit) must be exactly the manifest's test set: `tier_union.py`
# (defined near the top of this file) is the checker; the live section runs it on the run's JSON reports, here it runs on fixtures. Every expected test has exactly one outcome across the pieces, none
# missing (a test that did not run counts as missing), none twice, none unexpected, a piece with no report is named; passed / failed / flaky / skipped are summed.
# The fixtures are a SMALL fixed tier of their own (four projects, three specs), not today's: a spec added to the real table must not turn these red, only the rules over the real tree do.
fx="$tmp/fx"; mkdir -p "$fx/e2e"
cat >"$fx/constants.ts" <<'FXC'
export const PROJECT_DEFS = [
  { name: 'narrow', width: 360, scheme: 'light' },
  { name: 'medium', width: 768, scheme: 'light' },
  { name: 'wide', width: 1280, scheme: 'light' },
  { name: 'narrow-dark', width: 360, scheme: 'dark' },
] as const;
export const SPEC_TABLE_JSON = `{
  "rows.spec.ts": { "projects": "all", "perRow": ["{c}: {i} (ltr)"], "fixed": [] },
  "focus.spec.ts": { "projects": ["narrow", "narrow-dark"], "perRow": ["{c}: {i} focus ring"], "fixed": [] },
  "media.spec.ts": { "projects": ["narrow"], "perRow": [], "fixed": ["reduced motion: x"] }
}`;
FXC
cat >"$fx/time-limit.ts" <<'FXT'
export const WORKERS = 1;
export const BASE_MS = 0;
export const PER_TEST_MS = 1_000;
export const CEILING_MS = 1_000_000;
FXT
sed 's/CEILING_MS = 1_000_000/CEILING_MS = 2_000_000/' "$fx/time-limit.ts" >"$fx/time-limit-2x.ts"
sed 's/CEILING_MS = 1_000_000/CEILING_MS = 997_000/' "$fx/time-limit.ts" >"$fx/time-limit-edge.ts"
fxc="$fx/constants.ts"
union_driver="$tmp/union_driver.py"
cat >"$union_driver" <<'PYUD'
import copy, json, sys
ns = {"__name__": "union_checker"}
exec(compile(open(sys.argv[1]).read(), sys.argv[1], "exec"), ns)
ns["load"](sys.argv[2])
out = sys.argv[3] if len(sys.argv) > 3 else None
rows = [{"component": "A", "id": "x"}, {"component": "B", "id": "y"}]
def report(keys, status="expected", nres=1, duration=0):
    suites = {}
    for k in keys:
        p, f, title = k.split("|", 2)
        suites.setdefault(f, []).append({"title": title, "file": f, "tests": [{"projectName": p, "status": status, "results": [{"duration": duration}] * nres}]})
    return {"suites": [{"title": f, "file": f, "suites": [{"title": "d", "specs": s}]} for f, s in suites.items()]}
by_project = {p: ns["expected_keys"](rows, [p]) for p in ns["PROJECTS"]}
good = {p: report(k) for p, k in by_project.items()}
def variant(fn):
    pieces = copy.deepcopy(good); fn(pieces); return pieces
def drop_one(pieces): pieces["medium"]["suites"][0]["suites"][0]["specs"].pop()
def dup_one(pieces): pieces["wide"]["suites"][0]["suites"][0]["specs"].append(copy.deepcopy(good["wide"]["suites"][0]["suites"][0]["specs"][0]))
def cross_dup(pieces): pieces["medium"]["suites"][0]["suites"][0]["specs"].append(copy.deepcopy(good["narrow"]["suites"][0]["suites"][0]["specs"][0]))
def no_report(pieces): pieces["narrow-dark"] = None
def not_run(pieces): pieces["wide"]["suites"][0]["suites"][0]["specs"][0]["tests"][0]["results"] = []
def one_failed(pieces):
    pieces["narrow"]["suites"][0]["suites"][0]["specs"][0]["tests"][0]["status"] = "unexpected"
    pieces["narrow"]["suites"][0]["suites"][0]["specs"][1]["tests"][0]["status"] = "flaky"
def stranger(pieces): pieces["wide"]["suites"][0]["suites"][0]["specs"][0]["title"] = "A: not a row (ltr)"
all_keys = [k for ks in by_project.values() for k in ks]
single = {"all": report(all_keys)}
# a WHOLE run (one piece) with one test missing and one stranger in its place: the same count as the manifest's, so a count check alone passes it
swapped = list(all_keys); swapped[1] = "narrow|rows.spec.ts|A: not a row (ltr)"
single_stranger = {"all": report(swapped)}
cases = [("sharded", variant(lambda p: None)), ("single", single), ("single stranger", single_stranger), ("missing", variant(drop_one)), ("twice", variant(dup_one)), ("twice across pieces", variant(cross_dup)),
         ("no report", variant(no_report)), ("did not run", variant(not_run)), ("failed and flaky", variant(one_failed)), ("stranger", variant(stranger))]
for name, pieces in cases:
    ok, line = ns["union_verdict"](rows, pieces)
    print("%s: %s" % (name, line))
if out:
    json.dump({"rows": rows}, open(out + "/manifest.json", "w"))
    for name, rep in (("single-good", single["all"]), ("single-stranger", single_stranger["all"])):
        json.dump(rep, open("%s/%s.json" % (out, name), "w"))
    for p, rep in good.items():
        json.dump(rep, open("%s/sharded-%s.json" % (out, p), "w"))
    for ms in (600, 920, 921, 1000, 2000):
        json.dump(report(all_keys, duration=ms), open("%s/speed-%d.json" % (out, ms), "w"))
PYUD
union_want="$(cat <<'WANT'
sharded: UNION OK total=13 expected=13 passed=13 failed=0 flaky=0 skipped=0
single: UNION OK total=13 expected=13 passed=13 failed=0 flaky=0 skipped=0
single stranger: UNION BAD: 1 expected test(s) missing or not run (first: narrow|rows.spec.ts|B: y (ltr)); 1 test(s) not in the manifest's set (first: narrow|rows.spec.ts|A: not a row (ltr)); total=13 expected=13 passed=13 failed=0 flaky=0 skipped=0
missing: UNION BAD: 1 expected test(s) missing or not run (first: medium|rows.spec.ts|B: y (ltr)); total=12 expected=13 passed=12 failed=0 flaky=0 skipped=0
twice: UNION BAD: 1 test(s) reported twice (first: wide|rows.spec.ts|A: x (ltr)); total=14 expected=13 passed=14 failed=0 flaky=0 skipped=0
twice across pieces: UNION BAD: 1 test(s) reported twice (first: narrow|rows.spec.ts|A: x (ltr)); total=14 expected=13 passed=14 failed=0 flaky=0 skipped=0
no report: UNION BAD: piece narrow-dark has no report; 4 expected test(s) missing or not run (first: narrow-dark|focus.spec.ts|A: x focus ring); total=9 expected=13 passed=9 failed=0 flaky=0 skipped=0
did not run: UNION BAD: 1 expected test(s) missing or not run (first: wide|rows.spec.ts|A: x (ltr)); total=12 expected=13 passed=12 failed=0 flaky=0 skipped=0
failed and flaky: UNION OK total=13 expected=13 passed=11 failed=1 flaky=1 skipped=0
stranger: UNION BAD: 1 expected test(s) missing or not run (first: wide|rows.spec.ts|A: x (ltr)); 1 test(s) not in the manifest's set (first: wide|rows.spec.ts|A: not a row (ltr)); total=13 expected=13 passed=13 failed=0 flaky=0 skipped=0
WANT
)"
union_got="$(python3 -I -B "$union_driver" "$union_script" "$fxc" "$fx" 2>&1)"
if [[ "$union_got" == "$union_want" ]]; then pass "the union checker, on fixtures of a small fixed tier: 10 verdicts as stated (all pieces green = the same 13 tests as one run; a WHOLE run with one test missing and a stranger in its place at the same count is refused; missing, twice, twice across pieces, no report, did not run, a stranger refused; failed and flaky summed)"
else fail "the union checker's verdicts on fixtures" "$(diff <(echo "$union_want") <(echo "$union_got") | head -n 6 | head -c 500)"; fi
umut() { # <name> <old text of tier_union.py> <new text> <fixture whose verdict must change>: the mutant's verdict for that fixture differs from the real checker's (control: the real checker matched above)
  local f="$tmp/union_mut.py" got
  python3 -I -B - "$union_script" "$f" "$2" "$3" <<'PY' || { fail "union mutant '$1': the anchor is not there exactly once"; return; }
import sys
s = open(sys.argv[1]).read()
if s.count(sys.argv[3]) != 1: sys.exit(1)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  got="$(python3 -I -B "$union_driver" "$f" "$fxc" 2>&1)"
  if [[ "$(grep "^$4: " <<<"$got")" != "$(grep "^$4: " <<<"$union_want")" ]]; then pass "union mutant '$1' is RED on the fixture '$4' (control GREEN): $(grep "^$4: " <<<"$got" | head -c 110)"
  else fail "union mutant '$1' was not told apart on the fixture '$4'" "$(grep "^$4: " <<<"$got" | head -c 200)"; fi
}
umut "the missing check dropped" 'if missing:' 'if False:' "missing"
umut "the missing check dropped (a WHOLE run, one missing and one stranger at the same count)" 'if missing:' 'if False:' "single stranger"
umut "the stranger check dropped (a WHOLE run, one missing and one stranger at the same count)" '    if extra:
        problems.append("%d test(s) not' '    if False:
        problems.append("%d test(s) not' "single stranger"
umut "the twice check dropped" 'if twice:' 'if False:' "twice"
umut "a piece with no report is skipped silently" 'problems.append("piece %s has no report" % name)' 'pass' "no report"
umut "a test that did not run counts as an outcome" 'missing = sorted(k for k in wanted if not [o for o in seen.get(k, []) if o != "notrun"])' 'missing = sorted(k for k in wanted if k not in seen)' "did not run"
umut "a stranger test is not looked for" '    if extra:
        problems.append("%d test(s) not' '    if False:
        problems.append("%d test(s) not' "stranger"
umut "failed tests are summed as passed" '"unexpected": "failed"' '"unexpected": "passed"' "failed and flaky"
umut "the counts are not summed across pieces" 'counts[o] += 1' 'counts[o] = 1' "sharded"

# ---- the judgment of a run, ONE function for both modes: a whole run is ONE piece (named `all`), a sharded run has one per project. The live section calls it once, after the branch that
# runs the tier, so "the tests that ran are exactly the manifest's set" holds whatever the mode.
tier_judge() { # <constants.ts> <manifest.json> <expected test count> <name=report.json>...: prints the union line; succeeds only for UNION OK with every test passed
  local o rc
  o="$(python3 -I -B "$union_script" --constants="$1" "$2" "${@:4}" 2>&1)"; rc=$?
  printf '%s\n' "$o"
  [[ $rc -eq 0 && "$o" == "UNION OK total=$3 expected=$3 passed=$3 failed=0 flaky=0 skipped=0" ]]
}
tj() { tier_judge "$fxc" "$fx/manifest.json" 13 "$@" >/dev/null && echo green || echo red; }
tj_got="single-good:$(tj all="$fx/single-good.json") single-stranger:$(tj all="$fx/single-stranger.json") sharded:$(tj narrow="$fx/sharded-narrow.json" medium="$fx/sharded-medium.json" wide="$fx/sharded-wide.json" narrow-dark="$fx/sharded-narrow-dark.json") single-missing-report:$(tj all="$fx/none.json")"
if [[ "$tj_got" == "single-good:green single-stranger:red sharded:green single-missing-report:red" ]]; then pass "the judgment of a run, as a WHOLE run (one piece): the exact set is green; the same count with one test missing and one stranger is RED; no report is RED; the sharded pieces are green (one function, both modes)"
else fail "the judgment of a run (one piece or many)" "$tj_got"; fi
tj_mut() { # <name> <sed expression over the function text>: the mutant of tier_judge must call the single-stranger fixture green (its control, the real function, is red above)
  local m r
  m="$(declare -f tier_judge | sed "$2")"
  [[ "$m" != "$(declare -f tier_judge)" ]] || { fail "judgment mutant '$1' did not change the function"; return; }
  r="$( eval "$m"; tj all="$fx/single-stranger.json" )"
  if [[ "$r" == green ]]; then pass "judgment mutant '$1' is RED: a whole run with a missing test and a stranger at the same count is called green"; else fail "judgment mutant '$1' was not told apart"; fi
}
tj_mut "only the count is judged (as a whole run used to be)" 's/\[\[ \$rc -eq 0 \&\& "\$o" == "UNION OK total=\$3 expected=\$3 passed=\$3 failed=0 flaky=0 skipped=0" \]\]/[[ "$o" == *"total=$3 expected=$3 "* ]]/'
tj_mut "the union checker is not called" 's/python3 -I -B "\$union_script" --constants="\$1" "\$2" "\${@:4}" 2>&1/echo "UNION OK total=$3 expected=$3 passed=$3 failed=0 flaky=0 skipped=0"/'
# the live section must call it ONCE, after the branch that runs the tier (not inside one mode's branch): the text of this very file, checked as a rule and proven on a moved call
judge_wired() { # <text of the live section>: one tier_judge call, and it follows the sentinel that ends the mode branches
  local t="$1" n before
  n="$(grep -c 'tier_judge "\$' <<<"$t")"
  before="$(awk -v s='# ---- the judgment of the run' '(i = index($0, s)) {printf "%s", substr($0, 1, i - 1); exit} {print}' <<<"$t")"
  [[ "$n" == 1 && "$t" == *'# ---- the judgment of the run'* && "$before" != *'tier_judge "$'* ]]
}
live_text="$(python3 -I -B -c 'import sys; s = open(sys.argv[1], "rb").read().rstrip(b"\n"); m = b"\n# ---- live section\n"; i = s.find(m); sys.stdout.buffer.write(s[i + len(m):] if i >= 0 else s)' "${BASH_SOURCE[0]}")"; live_rc=$?   # text after the marker, the whole text when it is absent: what the old ${self#*marker} gave (which was quadratic: 8 s)
if [[ $live_rc -ne 0 ]]; then fail "the live section text could not be read (python3 exited $live_rc)"
elif judge_wired "$live_text"; then pass "the live section judges a run through ONE call of tier_judge, after the mode branches (a whole run and a sharded one take the same path)"; else fail "the live section does not call tier_judge exactly once, after the mode branches"; fi
callline="$(grep '# JUDGE$' <<<"$live_text")"
moved="${live_text/"$callline"/}"; moved="${moved/'# ---- the judgment of the run'/"$callline"$'\n''# ---- the judgment of the run'}"
if ! judge_wired "$moved"; then pass "mutant: the judgment call moved before the sentinel (into a mode's branch) is RED"; else fail "mutant: a judgment call inside a mode branch was not told apart"; fi
unset self live_text moved callline

# ---- the spec table is the ONE source of the tier's shape: the file set must equal its keys (fixtures, and the real tree in the checker below); the suite's numbers are derived from its parse
for f in rows focus media; do : >"$fx/e2e/$f.spec.ts"; done
files_out() { python3 -I -B "${1:-$union_script}" --constants="${2:-$fxc}" --files "$fx/e2e" 2>&1; }
[[ "$(files_out)" == "SPECS OK: 3 spec file(s) = the 3 row(s) of the table, 4 project(s)" ]] && pass "the spec file set equals the table's keys (fixture of three specs)" || fail "the spec file-set rule on its fixture" "$(files_out | head -c 200)"
: >"$fx/e2e/extra.spec.ts"; fo="$(files_out)"; rm -f "$fx/e2e/extra.spec.ts"
[[ "$fo" == "SPECS BAD: spec file(s) with no row in the table: extra.spec.ts" ]] && pass "a spec file with no row in the table is RED (a new spec cannot run uncounted, its tests would exceed the limit): $fo" || fail "an extra spec file was not refused" "$fo"
mv "$fx/e2e/media.spec.ts" "$fx/media.gone"; fo="$(files_out)"; mv "$fx/media.gone" "$fx/e2e/media.spec.ts"
[[ "$fo" == "SPECS BAD: table row(s) with no spec file: media.spec.ts" ]] && pass "a table row with no spec file is RED (a removed spec cannot stay counted): $fo" || fail "a removed spec was not refused" "$fo"
umutf() { # <name> <old text of tier_union.py> <new text> <expected output of the mutant on the stated fixture> <fixture: extra | gone>
  local f="$tmp/union_mutf.py" o
  python3 -I -B - "$union_script" "$f" "$2" "$3" <<'PY' || { fail "spec-set mutant '$1': the anchor is not there exactly once"; return; }
import sys
s = open(sys.argv[1]).read()
if s.count(sys.argv[3]) != 1: sys.exit(1)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  if [[ "$5" == extra ]]; then : >"$fx/e2e/extra.spec.ts"; o="$(files_out "$f")"; rm -f "$fx/e2e/extra.spec.ts"
  else mv "$fx/e2e/media.spec.ts" "$fx/media.gone"; o="$(files_out "$f")"; mv "$fx/media.gone" "$fx/e2e/media.spec.ts"; fi
  if [[ "$o" == SPECS\ OK* ]]; then pass "spec-set mutant '$1' is RED on the '$5' fixture (control: refused above): $o"; else fail "spec-set mutant '$1' was not told apart" "$o"; fi
}
umutf "the extra-spec rule dropped" '        out.append("spec file(s) with no row in the table: %s" % ", ".join(extra))' '        pass' x extra
umutf "the removed-spec rule dropped" '        out.append("table row(s) with no spec file: %s" % ", ".join(gone))' '        pass' x gone
sp_bad() { # <name> <sed expression over the fixture constants>: the strict parse refuses it
  local o; o="$(sed "$2" "$fxc" >"$fx/constants-bad.ts"; python3 -I -B "$union_script" --constants="$fx/constants-bad.ts" --projects 2>&1)"
  [[ "$o" == SPECS\ BAD:* ]] && pass "the strict parse refuses: $1 ($(head -c 90 <<<"$o"))" || fail "the strict parse accepted: $1" "$o"
}
sp_bad "a spec naming a project that does not exist" 's/"projects": \["narrow"\]/"projects": ["ghost"]/'
sp_bad "a table row with a key more" 's/"fixed": \["reduced motion: x"\]/"fixed": ["reduced motion: x"], "extra": 1/'
sp_bad "a project line of another shape" "s/{ name: 'wide', width: 1280, scheme: 'light' },/{ name: 'wide', width: 1280 },/"
sp_bad "a table that is not in the one template literal" 's/export const SPEC_TABLE_JSON = `{/export const SPEC_TABLE_JSON = "{/'

# ---- the early warning: the count at which the ceiling trips is COMPUTED from the limit's constants (time-limit.ts, read by a strict rule), never written twice. Fixtures use a small limit of their
# own (1 worker, 1 s a test, a ceiling of 1000 s: it trips at 1001 tests, fits 1000) and the fixture tier above (6 tests per row and 1 more: 6 x rows + 1).
hr() { python3 -I -B "${3:-$union_script}" --constants="$fxc" --headroom "${2:-$fx/time-limit.ts}" "$1" 2>&1; }
hr_want() { echo "HEADROOM $1: $2 rows make $3 tests; the ceiling trips at ${4:-1001} tests (${5:-1000} fit one run); $6 more row(s) fit before it, and the early warning starts at ${7:-901} tests"; }
hr_got="$(hr 149; hr 150; hr 166; hr 167; hr 167 "$fx/time-limit-2x.ts"; hr 166 "$fx/time-limit-edge.ts")"
hr_exp="$(hr_want OK 149 895 '' '' 17; hr_want WARN 150 901 '' '' 16; hr_want WARN 166 997 '' '' 0; hr_want OVER 167 1003 '' '' 0; hr_want OK 167 1003 2001 2000 166 1801; hr_want WARN 166 997 998 997 0 899)"
[[ "$hr_got" == "$hr_exp" ]] && pass "the early warning's arithmetic: OK at 895 tests, WARN from 901 (within 10% of the 1001 at which the ceiling trips) with the rows that remain, OVER at 1003, WARN (not OVER) at exactly the last count that fits; a ceiling twice as high moves the count to 2001 (computed from the constants, not written twice)" || fail "the early warning's arithmetic" "$(diff <(echo "$hr_exp") <(echo "$hr_got") | head -n 4 | head -c 400)"
# the SHARDED shape: the same fixture judged by its largest piece (narrow: 2 tests a row, 1 fixed): 167 rows are OVER as one run (1003 tests) and 335 tests as the largest of 4 pieces, with 332 more rows before the ceiling
hr_pg="$(python3 -I -B "$union_script" --constants="$fxc" --headroom "$fx/time-limit.ts" 167 --by-piece 2>&1)"
hr_pw="HEADROOM OK: 167 rows make 335 tests in the largest of 4 pieces (narrow; 1003 in all); the ceiling trips at 1001 tests (1000 fit one run); 332 more row(s) fit before it, and the early warning starts at 901 tests"
[[ "$hr_pg" == "$hr_pw" ]] && pass "the early warning by piece: a tier whose whole count is past the ceiling is judged by its largest piece when sharded" || fail "the early warning by piece differs" "got: $hr_pg"
# the independent plan of a command line (tier_union.py --plan): the fixture tier is 2 rows -> narrow 5 tests (rows 2 + focus 2 + media 1), medium 2, wide 2, narrow-dark 4: 13 tests, 1 worker, 1000 ms a test, ceiling 1000000
echo '{"rows":[{"component":"A","id":"x"},{"component":"B","id":"y"}]}' >"$fx/manifest2.json"
python3 -I -B -c 'import json; print(json.dumps({"rows": [{"component": "C", "id": str(i)} for i in range(1100)]}))' >"$fx/manifest1100.json"
pl() { python3 -I -B "$union_script" --constants="$fxc" --plan "$fx/time-limit.ts" "${PL_MANIFEST:-$fx/manifest2.json}" "$@" 2>&1; }
pl_got="$(pl 1 1 derived; pl 1 1 derived narrow; pl 1 3 scaled narrow; pl 1 3 ceiling; pl 1 1 listing; pl 1 1 derived medium wide; PL_MANIFEST="$fx/manifest1100.json" pl 1 1 derived; PL_MANIFEST="$fx/manifest1100.json" pl 1 1 scaled; E2E_GLOBAL_TIMEOUT_MS=5000 pl 1 1 derived; E2E_GLOBAL_TIMEOUT_MS=99999999 pl 1 1 derived; E2E_GLOBAL_TIMEOUT_MS=5000 pl 1 1 listing; PWDEBUG=1 pl 1 1 derived; PWDEBUG=0 pl 1 1 derived)"
pl_exp="$(printf '%s\n' '13 13000 derived' '5 5000 derived' '15 15000 scaled' '13 1000000 ceiling' '13 1000000 listing' '4 4000 derived' REFUSED '6601 1000000 scaled' '13 5000 derived' '13 13000 derived' '13 1000000 listing' '13 1000000 ceiling' '13 13000 derived')"
[[ "$pl_got" == "$pl_exp" ]] && pass "the independent plan (tier_union.py --plan): derived is the size's limit and REFUSED past the ceiling, scaled counts the repeats and stops at the ceiling, ceiling and listing are the ceiling, the environment only lowers (never a listing's), PWDEBUG makes a run a ceiling run" || fail "the independent plan (tier_union.py --plan) gave other plans than the arithmetic of the constants" "$(diff <(echo "$pl_exp") <(echo "$pl_got") | head -n 6 | tr '\n' ' ' | head -c 300)"
# the runner's option table (time-limit.ts) against a help text: the fixture is the one the unit test holds, copied from the real output; a flag the sets lack, or an arity that differs, or a flag the help lacks, is DRIFT
help_fix="$tmp/help-fixture.txt"; sed -n '/^const RUNNER_HELP_OPTIONS = `$/,/^`;$/p' "$gal/test/time-limit.test.ts" | sed '1d;$d' >"$help_fix"
hd() { python3 -I -B "$union_script" --constants="$fxc" --help-drift "$gal/e2e/support/time-limit.ts" 2>&1; }
hd_ok="$(hd <"$help_fix")"
hd_new="$( { cat "$help_fix"; echo '  --brand-new <x>                  A new option that takes a value'; } | hd)"
hd_arity="$(sed 's/^  --list  /  --list <x>/' "$help_fix" | hd)"
hd_gone="$(grep -v '^  --output ' "$help_fix" | hd)"
hd_empty="$(echo 'nothing here' | hd)"
hd_vari="$(sed 's/^  -g, --grep <grep>/  -g, --grep <grep...>/' "$help_fix" | hd)"   # an option becomes variadic in the help
hd_novar="$(sed 's/<project-name\.\.\.>/<project-name>   /' "$help_fix" | hd)"   # --project stops being variadic in the help
hd_alias="$(sed 's/^  -j, --workers /  -k, --workers /' "$help_fix" | hd)"   # an alias changes
if [[ "$hd_ok" == "HELP OK: "* && "$hd_new" == "HELP DRIFT: --brand-new"* && "$hd_arity" == "HELP DRIFT: --list (a value)"* && "$hd_gone" == *"the table lists option(s) the help lacks: --output"* && "$hd_empty" == "HELP BAD"* \
  && "$hd_vari" == "HELP DRIFT: variadic option(s) differ: the help has ['--grep', '--project'], the table's VARIADIC_OPTIONS has ['--project']"* && "$hd_novar" == "HELP DRIFT: variadic option(s) differ: the help has [], the table's VARIADIC_OPTIONS has ['--project']"* \
  && "$hd_alias" == *"alias(es) differ"*"('-k', '--workers')"* ]]; then pass "the option-table drift check (tier_union.py --help-drift) is green on the unit test's help fixture ($hd_ok) and RED for a new option, a changed arity, a flag the help lacks, a text with no option, an option that becomes variadic, one that stops being variadic, and a changed alias"
else fail "the option-table drift check (tier_union.py --help-drift)" "ok='$hd_ok' new='$hd_new' arity='$hd_arity' gone='$hd_gone' empty='$hd_empty' vari='$hd_vari' novar='$hd_novar' alias='$hd_alias'"; fi
umuth() { # <name> <old> <new> <rows> <time-limit fixture> <status the control gives>: the mutant's line differs from the control's
  local f="$tmp/union_muth.py" o
  python3 -I -B - "$union_script" "$f" "$2" "$3" <<'PY' || { fail "early-warning mutant '$1': the anchor is not there exactly once"; return; }
import sys
s = open(sys.argv[1]).read()
if s.count(sys.argv[3]) != 1: sys.exit(1)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  o="$(hr "$4" "$5" "$f")"
  if [[ "$o" != "$(hr "$4" "$5")" ]]; then pass "early-warning mutant '$1' is RED at $4 rows (control: $6): $(head -c 40 <<<"$o")"; else fail "early-warning mutant '$1' was not told apart" "$o"; fi
}
umuth "the warning threshold dropped" 'elif tests * 10 >= trips * 9:' 'elif False:' 150 "$fx/time-limit.ts" WARN
umuth "the trip point is the last count that fits, not the first that does not" 'trips = last + 1' 'trips = last' 167 "$fx/time-limit-2x.ts" OK
umuth "the ceiling is written a second time (a literal) instead of read" '(L["CEILING_MS"] - L["BASE_MS"])' '(1000000 - L["BASE_MS"])' 167 "$fx/time-limit-2x.ts" OK
umuth "a count at the ceiling is called over" 'if tests > last:' 'if tests >= last:' 166 "$fx/time-limit-edge.ts" WARN
HR_FLAG_BODY='{ [[ "$(grep -c . "$1" 2>/dev/null)" -ge 2 ]] && echo --by-piece; }'   # the switch: a shards file of two or more lines means the tier is sharded
eval "hr_flag() $HR_FLAG_BODY"
# by-piece fixture cases (narrow = 2 tests a row + 1 fixed; ceiling trips at 1001): 450 rows -> narrow 901 = WARN (the boundary), 500 rows -> narrow 1001 = OVER with status 1, 449 rows -> 899 = OK
hrp() { python3 -I -B "${2:-$union_script}" --constants="$fxc" --headroom "$fx/time-limit.ts" "$1" --by-piece 2>&1; }
hp_ok="$(hrp 449)"; hp_w="$(hrp 450)"; hp_o="$(hrp 500)"; python3 -I -B "$union_script" --constants="$fxc" --headroom "$fx/time-limit.ts" 500 --by-piece >/dev/null 2>&1; hp_rc=$?
if [[ "$hp_ok" == "HEADROOM OK: 449 rows make 899 tests in the largest"* && "$hp_w" == "HEADROOM WARN: 450 rows make 901 tests in the largest"* && "$hp_o" == "HEADROOM OVER: 500 rows make 1001 tests in the largest"* && $hp_rc -eq 1 ]]; then pass "the early warning by piece: OK at 899, WARN from 901, OVER at 1001 with exit status 1 (one piece past the ceiling)"; else fail "the early warning by piece: boundaries differ" "$hp_ok | $hp_w | $hp_o | rc $hp_rc"; fi
# mutants of the by-piece path: the argv parsing, and the shards-file switch
python3 -I -B - "$union_script" "$tmp/union_piece.py" <<'PY'
import sys
s = open(sys.argv[1]).read(); a = '"--by-piece" in argv[3:]'
assert s.count(a) == 1
open(sys.argv[2], "w").write(s.replace(a, "False", 1))
PY
[[ "$(hrp 500 "$tmp/union_piece.py")" != "$hp_o" && "$(hrp 500 "$tmp/union_piece.py")" == "HEADROOM OK"* || "$(hrp 500 "$tmp/union_piece.py")" == "HEADROOM OVER: 500 rows make 3001 tests;"* ]] && pass "by-piece mutant: the --by-piece argument is not read: RED (the whole-tier count 3001 replaces the piece's 1001)" || fail "by-piece mutant: the argument parsing was not told apart" "$(hrp 500 "$tmp/union_piece.py")"
printf 'narrow\nmedium\nwide\nnarrow-dark\n' >"$tmp/shards4"; printf 'narrow\n' >"$tmp/shards1"
hf_ctl="$(hr_flag "$tmp/shards4")|$(hr_flag "$tmp/shards1")"
eval "hr_flag() ${HR_FLAG_BODY//-ge 2/-ge 9}"; hf_mut="$(hr_flag "$tmp/shards4")|$(hr_flag "$tmp/shards1")"
eval "hr_flag() ${HR_FLAG_BODY//-ge 2/-ge 0}"; hf_mut0="$(hr_flag "$tmp/shards4")|$(hr_flag "$tmp/shards1")"
eval "hr_flag() $HR_FLAG_BODY"
[[ "$hf_ctl" == "--by-piece|" && "$hf_mut" == "|" && "$hf_mut0" == "--by-piece|--by-piece" ]] && pass "by-piece mutants: the shards switch (4 lines -> flag, 1 line -> none) is RED when the threshold is raised (flag lost) or lowered (flag on an unsharded tier)" || fail "by-piece switch mutants not told apart" "ctl $hf_ctl mut $hf_mut mut0 $hf_mut0"
# the REAL tree: the constants are read, the estimate of rows is a text count (an estimate: rows made another way are missed; the live run uses the manifest), and a tier near its ceiling WARNS
real_consts="$gal/e2e/support/constants.ts"; real_tl="$gal/e2e/support/time-limit.ts"
# a sharded tier (e2e/shards, two or more lines: the unit's CI runs one job per line, each bounded by its own limit) is judged by its LARGEST piece; the hermetic rule on the shards file keeps the lines equal to the projects
hr_piece="$(hr_flag "$gal/e2e/shards")"
est_rows="$(python3 -I -B "$union_script" --constants="$real_consts" --rows-estimate "$ui_rows" 2>&1)"
if [[ "$est_rows" =~ ^[0-9]+$ ]]; then
  hr_real="$(python3 -I -B "$union_script" --constants="$real_consts" --headroom "$real_tl" "$est_rows" $hr_piece 2>&1)"
  case "$hr_real" in
    "HEADROOM OK"*) pass "the tier's headroom (rows estimated from the text of the rows files, a lower bound): ${hr_real#HEADROOM OK: }";;
    "HEADROOM WARN"*) echo "WARN the tier is within 10% of the ceiling at which it must be sharded: ${hr_real#HEADROOM WARN: }"; pass "the tier's headroom is read (WARN printed above, not a failure)";;
    *) fail "the tier's headroom: the tier already passes the ceiling, or the constants cannot be read" "$hr_real";;
  esac
else fail "the rows of the package could not be counted from their text" "$est_rows"; fi

# ---- the speed figures of a run (the mean duration of a test and the share of the limit used) and their one threshold: a WARNING from 0.92 s (1.5 x the 0.61 s quiet mean measured at 931 tests). There is NO failure on
# speed: it could not fire on a green run (see SPEED_WARN_MS in tier_union.py), the time limit is the hard bound. A run with no test in its reports still FAILS.
sp() { python3 -I -B "${SP_SCRIPT:-$union_script}" --constants="$fxc" --speed "$@" 2>&1; echo "rc=$?"; }
sp_got="$(sp "all=$fx/speed-600.json:6:100000"; sp "all=$fx/speed-920.json:6:100000"; sp "all=$fx/speed-921.json:6:100000"; sp "all=$fx/speed-2000.json:6:100000"; sp "narrow=$fx/speed-600.json:30:100000" "wide=$fx/speed-600.json:60:100000")"
sp_exp="SPEED OK: mean test duration 0.60 s over 13 tests (warn above 0.92 s; the time limit is the hard bound); 6% of the limit used (largest piece: all)
rc=0
SPEED OK: mean test duration 0.92 s over 13 tests (warn above 0.92 s; the time limit is the hard bound); 6% of the limit used (largest piece: all)
rc=0
SPEED WARN: mean test duration 0.92 s over 13 tests (warn above 0.92 s; the time limit is the hard bound); 6% of the limit used (largest piece: all)
rc=0
SPEED WARN: mean test duration 2.00 s over 13 tests (warn above 0.92 s; the time limit is the hard bound); 6% of the limit used (largest piece: all)
rc=0
SPEED OK: mean test duration 0.60 s over 26 tests (warn above 0.92 s; the time limit is the hard bound); 60% of the limit used (largest piece: wide)
rc=0"
[[ "$sp_got" == "$sp_exp" ]] && pass "the speed figures: 0.60 s a test is OK, 0.920 s is OK, 0.921 s and 2.0 s WARN (never a failure); the share of the limit is the largest piece's (60% of two pieces)" || fail "the speed figures" "$(diff <(echo "$sp_exp") <(echo "$sp_got") | head -n 4 | head -c 400)"
umuts() { # <name> <old> <new> <fixture file>: the mutant's first output line differs from the real checker's on that fixture
  local f="$tmp/union_muts.py" o
  python3 -I -B - "$union_script" "$f" "$2" "$3" <<'PY' || { fail "speed mutant '$1': the anchor is not there exactly once"; return; }
import sys
s = open(sys.argv[1]).read()
if s.count(sys.argv[3]) != 1: sys.exit(1)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  o="$(SP_SCRIPT="$f" sp "all=$fx/$4:6:100000" | head -n 1)"
  if [[ "$o" != "$(sp "all=$fx/$4:6:100000" | head -n 1)" ]]; then pass "speed mutant '$1' is RED on $4 (control: $(sp "all=$fx/$4:6:100000" | head -n 1 | cut -c1-38)): $(head -c 38 <<<"$o")"; else fail "speed mutant '$1' was not told apart" "$o"; fi
}
umuts "the warn threshold is inclusive" 'mean > SPEED_WARN_MS' 'mean >= SPEED_WARN_MS' speed-920.json
umuts "a slow run never warns" 'status = "WARN" if mean > SPEED_WARN_MS else "OK"' 'status = "OK"' speed-2000.json
umuts "a failure threshold is back (it could not fire on a green run)" 'status = "WARN" if mean > SPEED_WARN_MS else "OK"' 'status = "FAIL" if mean > 1830 else ("WARN" if mean > SPEED_WARN_MS else "OK")' speed-2000.json
umuts "the share is taken of the wall in ms, not of the limit" '100.0 * wall * 1000 / limit_ms' '100.0 * wall / limit_ms' speed-600.json

# ---- the text check (an EARLY WARNING only; it cannot prove that nothing else writes): every anchor the block declares is used by some live mutant, so a dead
# entry (a mutant deleted, its anchor left behind) rots no more. Only the text after the live-section marker is read as mutants. What text cannot say honestly
# is "this suite writes nowhere else": a ban list over shell text never closes (a helper defined before the marker, `sed -E -i`, `install`, `git checkout`, a
# redirect through a variable all write). The PROOF is the run-time comparison in the live section: every live mutant is applied through `mutant` /
# `stays_green`, and the files that differ from the pristine copy afterwards must EQUAL the files the helpers logged (patch1, gpatch, wrows, and theme_rebuild for
# what the theme's build wrote); patch1 itself refuses a file outside the gallery whose (file, anchor) pair the block does not declare. The harness is itself
# proven: refusals and accepted controls in the live section, and a hermetic fixture that runs the real functions.
use_script="$tmp/anchoruse.py"
cat >"$use_script" <<'PYU'
import re, sys
MARK = "\n# ---- live" + " section\n"
src = open(sys.argv[1], encoding="utf-8").read()
if src.count(MARK) != 1:
    print("FAIL the live-section marker occurs %d times, not once: the anchor-use check cannot tell the mutants from the rest" % src.count(MARK)); sys.exit(0)
head, tail = src.split(MARK)
table = re.findall(r'^anchor (A_[A-Z0-9_]+) "\$(F_[A-Z0-9_]+)" ', head, re.M)
used = set(re.findall(r'\$\{?(A_[A-Z0-9_]+)', "\n".join(l for l in tail.splitlines() if not l.lstrip().startswith("#"))))
out = ["FAIL anchor %s is declared in the block and used by no live mutant (a dead entry rots: delete it)" % a for a, f in table if a not in used]
if not table: out.append("FAIL the anchor-use check found no table (it would pass nothing)")
print("\n".join(out) if out else "ok   every one of the %d declared anchors is used by a live mutant (early warning; the live write check is the proof that nothing else writes)" % len(table))
PYU
check_use() { python3 -I -B "$use_script" "$1" 2>&1; }
self="${BASH_SOURCE[0]}"
c="$(check_use "$self")"
report "$c"
if grep -q '^ok' <<<"$c"; then
  usepatch() { # <copy> head|tail <old> <new>: tail: the text occurs exactly once after the marker; head: the first occurrence before it
    python3 -I -B - "$@" <<'PY'
import sys
p, part, old, new = sys.argv[1:5]
M = "\n# ---- live" + " section\n"
h, t = open(p).read().split(M)
if part == "head":
    if old not in h: sys.exit(1)
    h = h.replace(old, new, 1)
else:
    if t.count(old) != 1: sys.exit(1)
    t = t.replace(old, new, 1)
open(p, "w").write(h + M + t)
PY
  }
  umut() { # <name> <reason regex> <head|tail> <old> <new>
    local name="$1" re="$2" part="$3" old="$4" new="$5" cp="$tmp/suite-copy-$RANDOM.sh"
    cp "$self" "$cp"
    if ! usepatch "$cp" "$part" "$old" "$new"; then fail "mutation: $name" "the patch changed nothing"; return; fi
    c="$(check_use "$cp")"
    if grep -E "^FAIL .*($re)" <<<"$c" >/dev/null; then pass "mutation: $name: the anchor-use check is RED ($(grep -E "^FAIL .*($re)" <<<"$c" | head -n 1 | cut -c1-100)); control GREEN above"
    else fail "mutation: $name: the anchor-use check was not RED for the stated reason" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
  }
  umut "an anchor is declared in the block and no mutant uses it" "anchor A_DEAD is declared in the block and used by no live mutant" head 'anchor A_TOKEN_SIZE ' 'anchor A_DEAD "$F_IN_CSS" "dead"
anchor A_TOKEN_SIZE '
fi

# ---- the structural entry counter: an entry is an object literal at the top level of the array, whatever its layout
mkdir -p "$tmp/ent"
ent() { printf '%s\n' "$2" >"$tmp/ent/$1.ts"; }
entc() { python3 -I -B "$checker" --entries "${3:-KNOWN_FAILURES}" "$tmp/ent/$1.ts" 2>&1; }
D='export const KNOWN_FAILURES: readonly KnownFailure[] = ['
ent one "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
];"
ent multi "$D
  {
    check: 'focus',
    component: 'X',
    row: 'y',
    reason: 'r',
    match: [/^x/],
  },
];"
ent two "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
  {
    check: 'rtl', component: 'Z',
    row: 'w', reason: 'q', match: [/^z/],
  },
];"
ent commented "$D
  // { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
  /* { check: 'rtl' }, */
];"
ent braces "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'a { and ] and } in a string, and \"quoted\" \\' too', match: [/\\{x\\]/, /[}\\]]/] },
];"
ent none "export const KNOWN_FAILURES: readonly KnownFailure[] = [];"
ent call "$D
  kf({ check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] }),
];"
ent spread "$D
  ...made,
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
];"
ent header "/*
export const KNOWN_FAILURES: readonly KnownFailure[] = [];
*/
// KNOWN_FAILURES = []
$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
  { check: 'rtl', component: 'Z', row: 'w', reason: 'q', match: [/^z/] },
];"
ent annot "export const KNOWN_FAILURES: readonly { a: 1; b: 2 }[] = [
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
];"
ent noinit "export const KNOWN_FAILURES: readonly KnownFailure[];"
ent t_concat "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
].concat(more);"
ent t_filter "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
].filter(live);"
ent t_or "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
] || other;"
ent t_const "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
] as const;"
ent t_satisfies "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
] satisfies readonly KnownFailure[];"
ent t_push "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
];
KNOWN_FAILURES.push(extra);"
ent t_index "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
];
KNOWN_FAILURES[0] = extra;"
ent t_reassign "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
];
KNOWN_FAILURES = [];"
ent t_read "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
];
export const n = KNOWN_FAILURES.map(f => f.row).length;
if (KNOWN_FAILURES.length == 1) {}"
ent t_nosemi "$D
  { check: 'focus', component: 'X', row: 'y', reason: 'r', match: [/^x/] },
]"
entcase() { # <fixture> <want> <what>: want is a count, or ERR (cannot count: fails closed)
  local got; got="$(entc "$1")"
  if [[ "$got" == "$2" || ( "$2" == ERR && "$got" == "ERR "* ) ]]; then pass "entry counter: $3 -> $2"; else fail "entry counter: $3" "want $2, got $got"; fi
}
entcase one 1 "a one-line entry"
entcase multi 1 "a multi-line entry (the formatter's layout)"
entcase two 2 "two entries in mixed layouts"
entcase commented 0 "a commented-out entry (line and block comments)"
entcase braces 1 "a pattern string and a regex holding { } ] are counted once"
entcase none 0 "the empty list"
entcase header 2 "a header comment naming the array (a block comment holding a whole declaration, a line comment) is not the list"
entcase annot 1 "a type annotation containing ; before the = (inside braces) is counted right"
entcase call ERR "an entry written as a call FAILS CLOSED (the scanner cannot count it)"
entcase spread ERR "a spread FAILS CLOSED"
entcase noinit ERR "a declaration with no initializer FAILS CLOSED"
entcase t_concat ERR "a list closed by ].concat( FAILS CLOSED (it holds more than the literal shows)"
entcase t_filter ERR "a list closed by ].filter( FAILS CLOSED"
entcase t_or ERR "a list closed by ] || other FAILS CLOSED"
entcase t_const 1 "a list closed by ] as const is counted"
entcase t_satisfies 1 "a list closed by ] satisfies <type> is counted"
entcase t_push ERR "a later KNOWN_FAILURES.push( anywhere in the file FAILS CLOSED"
entcase t_index ERR "a later KNOWN_FAILURES[0] = ... FAILS CLOSED"
entcase t_reassign ERR "a later reassignment of the name FAILS CLOSED"
entcase t_read 1 "reading the list (.map, .length ==) later in the file is not a write"
entcase t_nosemi ERR "a declaration the scanner cannot see closed by ; FAILS CLOSED"
[[ "$(entc call)" == "ERR kf ( { check : 'focus'"* ]] && pass "entry counter: the fail-closed finding names what it found at depth 1 ($(entc call | cut -c1-48))" || fail "entry counter: the finding does not name the call" "$(entc call)"
pin() { printf '%s\n' "$2" >"$tmp/ent/$1.ts"; python3 -I -B "$checker" --pin KNOWN_FAILURES_PINNED "$tmp/ent/$1.ts" 2>&1; }
[[ "$(pin p1 'export const KNOWN_FAILURES_PINNED = 3;')" == 3 && "$(pin p2 'export const KNOWN_FAILURES_PINNED = 1 + 2;')" == bad && "$(pin p3 '// export const KNOWN_FAILURES_PINNED = 5;')" == None && "$(pin p4 'export const KNOWN_FAILURES_PINNED = 0x2;')" == bad ]] && pass "pin reader: a plain integer is read, an expression or a hex literal is refused (fails closed), a commented-out pin is none" || fail "pin reader" "$(pin p1 'export const KNOWN_FAILURES_PINNED = 3;') $(pin p2 'export const KNOWN_FAILURES_PINNED = 1 + 2;')"
# the mutants of the scanner, each on a copy: the control (the unmutated scanner on the same fixture) is GREEN first
cmut() { # <name> <fixture> <want unmutated> <want mutated> <old> <new> [<old2> <new2>]
  local cm="$tmp/check-mut-$RANDOM.py" a b; cp "$checker" "$cm"
  a="$(python3 -I -B "$checker" --entries KNOWN_FAILURES "$tmp/ent/$2.ts" 2>&1)"
  if [[ "$a" == "$3"* ]] && patch "$cm" "$5" "$6" && { [[ -z "${7:-}" ]] || patch "$cm" "$7" "$8"; }; then
    b="$(python3 -I -B "$cm" --entries KNOWN_FAILURES "$tmp/ent/$2.ts" 2>&1)"
    if [[ "$b" != "$3"* && "$b" == "$4"* ]]; then pass "mutation: $1: RED on the $2 fixture (counts '$b', not '$3'); the unmutated scanner gives '${a:0:20}'"
    else fail "mutation: $1 was not RED on the $2 fixture" "mutated: $b"; fi
  else fail "mutation: $1" "control not green or the patch changed nothing ($a)"; fi
}
cmut "the fail-closed branches removed (a call is skipped, the object inside it is counted)" call ERR 1 '                return None, snippet(toks, k)' '                k += 1; continue' '                return None, snippet(toks, k)' '                k += 1; continue'
cmut "comment blanking removed (the declaration inside a header comment is taken for the list)" header 2 0 '    text = blank_comments(src)' '    text = src'
cmut "the closing-tail check removed (a list closed by .concat( is counted as its literal)" t_concat ERR 1 '        if kind == "p" and t == "]": return tail_ok(src, name, toks, k, count)' '        if kind == "p" and t == "]": return count, None'
cmut "the closing-tail check removed (a later .push( on the list goes unseen)" t_push ERR 1 '        if kind == "p" and t == "]": return tail_ok(src, name, toks, k, count)' '        if kind == "p" and t == "]": return count, None'

# ---- unit-test and typecheck files exist and the gallery has no committed build output
if [[ -d "$gal/node_modules" || -d "$gal/.e2e-out" || -d "$gal/dist" ]] && [[ -z "${PKG_SRC:-}" ]]; then fail "the gallery directory holds build output (node_modules, .e2e-out or dist)"; else pass "the gallery directory holds no build output"; fi
[[ -n "$(find "$gal/test" -name '*.test.ts' 2>/dev/null | head -n 1)" ]] && pass "the unit test script runs real test files (test/*.test.ts)" || fail "no unit test files"

# ---- mutations of the hermetic rules: each on a scratch placement, the unmutated placement of the same function GREEN first
if run_region hmut; then
place() { # <name>: gallery, web, rows dir and module.json copied side by side under $tmp/m/<name>
  local d="$tmp/m/$1"; mkdir -p "$d/web/e2e/support" "$d/rows"
  cp -R "$gal" "$d/gal"; cp -R "$web/e2e/." "$d/web/e2e/"; cp "$ui_rows"/* "$d/rows/"; cp "$ds_mod/module.json" "$ds_mod/README.md" "$d/"
  echo "$d"
}
chk() { run_checker "$1/gal" "$1/web" "$1/rows" "$1/module.json" "$root_mod"; }
d="$(place control)"; c="$(chk "$d")"
if grep -q '^FAIL' <<<"$c"; then fail "mutation control: the unmutated placement is GREEN" "$(grep '^FAIL' <<<"$c" | head -n 2 | head -c 300)"; ctl_ok=0
else pass "mutation control: the unmutated scratch placement is GREEN (every mutant below is placed the same way)"; ctl_ok=1; fi
hmut() { # <name> <expected FAIL regex> <patch file relative to the placement> <old> <new>
  local name="$1" re="$2" f="$3" old="$4" new="$5" d c
  [[ "$ctl_ok" == 1 ]] || { skip "mutation: $name" "its control is not green"; return; }
  d="$(place "$name")"
  if ! patch "$d/$f" "$old" "$new"; then fail "mutation: $name" "the patch changed nothing (anchor absent in $f)"; return; fi
  c="$(chk "$d")"
  if grep -E "^FAIL .*($re)" <<<"$c" >/dev/null; then pass "mutation: $name: the checker is RED ($(grep -E "^FAIL .*($re)" <<<"$c" | head -n 1 | cut -c1-110))"
  else fail "mutation: $name: the checker was not RED for the stated reason" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
}
hmut "one byte changed in a copied support file (a11y.ts)" "support file a11y.ts is byte-identical" "gal/e2e/support/a11y.ts" "analyze()" "analyze() "
hmut "the display condition of the inline exception dropped from the target-size verdict" "the inline exception of the target-size check" "gal/e2e/support/probes.ts" "if (f.display !== 'inline') return" "if (false) return"
hmut "the sentence condition of the inline exception dropped from the target-size verdict" "the inline exception of the target-size check" "gal/e2e/support/probes.ts" "if (!f.sentence) return" "if (false) return"
hmut "one byte changed in the shared pre-flight copy (preflight.ts)" "support file preflight.ts is byte-identical" "gal/e2e/support/preflight.ts" "process.exit(" "process.exit( "
hmut "one byte changed in the web app's overflow.ts (the gallery copy is now behind)" "support file overflow.ts is byte-identical" "web/e2e/support/overflow.ts" "TOLERANCE = 1" "TOLERANCE = 2"
hmut "the runner image differs from the web app's" "runner-image is byte-identical" "gal/e2e/runner-image" "sha256:1507" "sha256:1508"
hmut "the web fixture's guard changed (its hash moves)" "web app's e2e/support/fixtures.ts hash is the pinned one" "web/e2e/support/fixtures.ts" "FIRST_RENDER_MS = 30_000" "FIRST_RENDER_MS = 31_000"
hmut "the gallery fixture loses the page-error guard" "gallery fixture keeps the web fixture's guard" "gal/e2e/support/fixtures.ts" "weberror" "web_err"
hmut "the rows glob is narrowed to one component" "src/discover.ts takes rows with ONE glob" "gal/src/discover.ts" "rows/*.rows.tsx'" "rows/Button.rows.tsx'"
if [[ "$ctl_ok" == 1 ]]; then
  d="$(place unmatched-rows)"; cp "$d/rows/Switch.rows.tsx" "$d/rows/Zed.rows.ts"; c="$(chk "$d")"
  if grep -E "^FAIL .*would NOT render Zed.rows.ts" <<<"$c" >/dev/null; then pass "mutation: a rows file the glob does not match appears in the package: the checker is RED (would NOT render Zed.rows.ts)"
  else fail "mutation: an unmatched rows file was not caught" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
fi
hmut "a rows file is imported by name" "no rows file is imported by name" "gal/src/main.tsx" "import { discover }" "import { rows as r0 } from '../../../packages/ui/test/rows/Button.rows'; import { discover }"
hmut "a dependency pinned outside the catalog" "every dependency is catalog:" "gal/package.json" '"react": "catalog:"' '"react": "19.3.1"'
hmut "the apps placement removed from the module manifest" "places apps/\*\* and packages/\*\*" "module.json" '"apps/**": "root"' '"apps/x": "root"'
hmut "the gallery unit removed from the module manifest" "declares the unit gallery" "module.json" '"id": "gallery"' '"id": "galleryx"'
hmut "a gallery port equal to the web app's" "do not collide with the web app's" "gal/e2e/support/constants.ts" "APP_PORT = 4183" "APP_PORT = 4173"
hmut "a spec skips a test" "none focused or skipped" "gal/e2e/index.spec.ts" "test('an address that names no row" "test.skip('an address that names no row"
hmut "a spec imports the runner directly" "none focused or skipped" "gal/e2e/focus.spec.ts" "import { settled, test } from './support/fixtures.ts';" "import { settled } from './support/fixtures.ts'; import { test } from '@playwright/test';"
hmut "a derived number is restated in the README's time limit paragraph" "restates no derived number" "README.md" "The time limit. The tier is bounded, and the bound follows its size:" "The time limit. The tier is bounded, and the bound follows its size (612 s today):"
hmut "the README's time limit paragraph stops saying where the derived numbers are printed" "restates no derived number" "README.md" "applied-limit.json" "applied-limit.jsn"
hmut "a figure is restated inside a code span of the README's time limit paragraph (a count with a unit)" "restates no derived number" "README.md" "The time limit. The tier is bounded, and the bound follows its size:" "The time limit. The tier is bounded, and the bound follows its size (\`931 tests\` today):"
hmut "a bare number is restated inside a code span of the README's time limit paragraph" "restates no derived number" "README.md" "The time limit. The tier is bounded, and the bound follows its size:" "The time limit. The tier is bounded, and the bound follows its size (\`612\`):"
hmut "the shards file misses a project of the table (a project that silently stops running in CI)" "e2e/shards names exactly the projects.*missing narrow-dark" "gal/e2e/shards" $'narrow-dark\n' ""
hmut "the shards file names a stranger" "e2e/shards names exactly the projects.*stranger ghost" "gal/e2e/shards" $'narrow-dark\n' $'narrow-dark\nghost\n'
hmut "a project is added to the table and not to the shards file" "e2e/shards names exactly the projects.*missing tablet" "gal/e2e/support/constants.ts" "  { name: 'narrow-dark', width: 360, scheme: 'dark' }," $'  { name: \'tablet\', width: 1024, scheme: \'light\' },\n  { name: \'narrow-dark\', width: 360, scheme: \'dark\' },'
hmut "the shards file repeats a project" "e2e/shards follows the root's grammar.*repeats 'wide'" "gal/e2e/shards" $'narrow-dark\n' $'narrow-dark\nwide\n'
hmut "the shards file has no final newline" "e2e/shards follows the root's grammar.*no final newline" "gal/e2e/shards" $'narrow-dark\n' "narrow-dark"
hmut2() { # <name> <expected FAIL regex> <file> <old1> <new1> <old2> <new2>: a mutant of two edits (a balanced change of the config)
  local name="$1" re="$2" f="$3" d c
  [[ "$ctl_ok" == 1 ]] || { skip "mutation: $name" "its control is not green"; return; }
  d="$(place "$name")"
  if ! patch "$d/$f" "$4" "$5" || ! patch "$d/$f" "$6" "$7"; then fail "mutation: $name" "the patch changed nothing (anchor absent in $f)"; return; fi
  c="$(chk "$d")"
  if grep -E "^FAIL .*($re)" <<<"$c" >/dev/null; then pass "mutation: $name: the checker is RED ($(grep -E "^FAIL .*($re)" <<<"$c" | head -n 1 | cut -c1-110))"
  else fail "mutation: $name: the checker was not RED for the stated reason" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
}
hmut2 "the config adds a project of its own in front of the table's (it would run in no CI shard)" "projects are EXACTLY the mapping" "gal/playwright.config.ts" "projects: PROJECT_DEFS.map(" "projects: [{ name: 'extra', use: {} }, ...PROJECT_DEFS.map(" $'  })),\n  webServer' $'  }))],\n  webServer'
hmut "the config appends a project to the table's with concat" "projects are EXACTLY the mapping" "gal/playwright.config.ts" $'  })),\n  webServer' $'  })).concat([{ name: 'extra', use: {} }]),\n  webServer'
hmut "the config declares a second projects key" "projects are EXACTLY the mapping" "gal/playwright.config.ts" "  webServer: [" $'  projects: [{ name: \'extra\', use: {} }],\n  webServer: ['
hmut "the config pushes a project after the table" "projects are EXACTLY the mapping" "gal/playwright.config.ts" "export default defineConfig({" $'const extra = []; extra.push(1);\nexport default defineConfig({'
hgreen() { # <name> <file> <old> <new>: a harmless change of the config; the checker must stay GREEN (an over-refusing rule fails the suite here)
  local name="$1" d c
  [[ "$ctl_ok" == 1 ]] || { skip "green control: $name" "its control is not green"; return; }
  d="$(place "$name")"
  if ! patch "$d/$2" "$3" "$4"; then fail "green control: $name" "the patch changed nothing (anchor absent in $2)"; return; fi
  c="$(chk "$d")"
  if grep -q '^FAIL' <<<"$c"; then fail "green control: $name: the checker refused a harmless change" "$(grep '^FAIL' <<<"$c" | head -n 1 | head -c 300)"
  else pass "green control: $name: the checker stays GREEN"; fi
}
CFG_IMP="import { APP_ORIGIN, APP_PORT, HOST, PROJECT_DEFS, SPEC_PROJECTS } from './e2e/support/constants.ts';"
CFG_IMP_NO="import { APP_ORIGIN, APP_PORT, HOST, SPEC_PROJECTS } from './e2e/support/constants.ts';"
hmut "the config imports PROJECT_DEFS from another file (the reviewer's reproducer: a second table)" "projects are EXACTLY the mapping.*PROJECT_DEFS is bound by" "gal/playwright.config.ts" "$CFG_IMP" "$CFG_IMP_NO"$'\nimport { PROJECT_DEFS } from \'./e2e/support/more-defs.ts\';'
hmut "the config binds PROJECT_DEFS by an import alias" "projects are EXACTLY the mapping.*PROJECT_DEFS is bound by" "gal/playwright.config.ts" "$CFG_IMP" "$CFG_IMP_NO"$'\nimport { OTHER as PROJECT_DEFS } from \'./e2e/support/more-defs.ts\';'
hmut "the config shadows PROJECT_DEFS with a local declaration" "projects are EXACTLY the mapping.*PROJECT_DEFS occurs 3 times" "gal/playwright.config.ts" "export default defineConfig({" $'const PROJECT_DEFS = [{ name: \'x\', width: 1, scheme: \'light\' }];\nexport default defineConfig({'
hmut2 "the built config is overridden by Object.assign and exported by name" "projects are EXACTLY the mapping.*Object.assign" "gal/playwright.config.ts" "export default defineConfig({" "const config = defineConfig({" $'  ],\n});' $'  ],\n});\nObject.assign(config, OVERRIDES);\nexport default config;'
hmut2 "the built config's projects are assigned after the fact" "projects are EXACTLY the mapping.*an assignment to a .+projects.+ property" "gal/playwright.config.ts" "export default defineConfig({" "const config = defineConfig({" $'  ],\n});' $'  ],\n});\nconfig.projects = [];\nexport default config;'
hmut "the projects expression itself differs (a width)" "projects are EXACTLY the mapping.*the .projects:. expression differs from the one pinned mapping" "gal/playwright.config.ts" "height: 800" "height: 801"
hgreen "a new use: option in the config" "gal/playwright.config.ts" "use: { baseURL: APP_ORIGIN, " "use: { locale: 'en-US', baseURL: APP_ORIGIN, "
hgreen "a second reporter in the config" "gal/playwright.config.ts" "['./e2e/support/guard-reporter.ts']]," "['./e2e/support/guard-reporter.ts'], ['list']],"
hgreen "an expect: option in the config" "gal/playwright.config.ts" "  outputDir:" $'  expect: { timeout: 5_000 },\n  outputDir:'
if [[ "$ctl_ok" == 1 ]]; then
  d="$(place shards-symlink)"; mv "$d/gal/e2e/shards" "$d/gal/e2e/shards.real" && ln -s shards.real "$d/gal/e2e/shards"; c="$(chk "$d")"
  if grep -E "^FAIL .*e2e/shards follows the root's grammar.*symlink" <<<"$c" >/dev/null; then pass "mutation: the shards file is a symlink: the checker is RED (symlink)"
  else fail "mutation: a symlinked shards file was not caught" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
  d="$(place shards-dir-symlink)"; mv "$d/gal/e2e" "$d/gal/e2e.real" && ln -s e2e.real "$d/gal/e2e"; c="$(chk "$d")"
  if grep -E "^FAIL .*e2e/shards follows the root's grammar.*symlink" <<<"$c" >/dev/null; then pass "mutation: the e2e directory is a symlink: the checker is RED (symlink)"
  else fail "mutation: a symlinked e2e directory was not caught" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
  d="$(place shards-unit-symlink)"; mv "$d/gal" "$d/gal.real" && ln -s gal.real "$d/gal"; c="$(chk "$d")"
  if grep -E "^FAIL .*e2e/shards follows the root's grammar.*unit directory apps/gallery is a symlink" <<<"$c" >/dev/null; then pass "mutation: the unit directory apps/gallery is a symlink: the checker is RED (unit directory apps/gallery is a symlink)"
  else fail "mutation: a symlinked unit directory was not caught" "$(head -c 200 <<<"$c" | tr '\n' ' ')"; fi
fi
hmut "the global time bound is removed from the config" "keeps the guard reporter and a global time bound" "gal/playwright.config.ts" "  globalTimeout," ""
hmut "the derived time limit is replaced by a fixed one" "the time limit is DERIVED from the test count" "gal/playwright.config.ts" "globalTimeout = plan.ms;" "globalTimeout = 360_000;"
hmut "a stale server may be reused" "never reused" "gal/playwright.config.ts" "reuseExistingServer: false" "reuseExistingServer: true"
hmut "the known-failure list grows by one entry" "known-failure list has the pinned" "gal/e2e/support/known-failures.ts" "export const KNOWN_FAILURES: readonly KnownFailure[] = [];" "export const KNOWN_FAILURES: readonly KnownFailure[] = [
  { check: 'focus', component: 'X', row: 'y', reason: 'a made-up entry', match: [/^x/] },
];"
hmut "the known-failure list gets an entry written as a call (the reviewer's reproducer: two entries, one uncounted)" "cannot count the known-failure list from its text \\(found .kf \\(" "gal/e2e/support/known-failures.ts" "export const KNOWN_FAILURES: readonly KnownFailure[] = [];" "export const KNOWN_FAILURES: readonly KnownFailure[] = [
  { check: 'focus', component: 'X', row: 'y', reason: 'a made-up entry', match: [/^x/] },
  kf({ check: 'rtl', component: 'Z', row: 'w', reason: 'q', match: [/^z/] }),
];"
hmut "the known-failure pin is raised with no entry" "known-failure list has the pinned" "gal/e2e/support/known-failures.ts" "export const KNOWN_FAILURES_PINNED = 0;" "export const KNOWN_FAILURES_PINNED = 1;"
hmut "the known-failure pin is written as an expression" "cannot read KNOWN_FAILURES_PINNED" "gal/e2e/support/known-failures.ts" "export const KNOWN_FAILURES_PINNED = 0;" "export const KNOWN_FAILURES_PINNED = 0 + 0;"
hmut "a header comment names the array and the real list has an entry" "known-failure list has the pinned" "gal/e2e/support/known-failures.ts" "export const KNOWN_FAILURES: readonly KnownFailure[] = [];" "/*
export const KNOWN_FAILURES: readonly KnownFailure[] = [];
*/
export const KNOWN_FAILURES: readonly KnownFailure[] = [
  { check: 'focus', component: 'X', row: 'y', reason: 'a made-up entry', match: [/^x/] },
];"
hmut "the rows spec filters the containment and target-size checks to a list of components" "rows.spec.ts runs the containment and the target-size checks on EVERY row" "gal/e2e/rows.spec.ts" "for (const row of readManifest()) {" "for (const row of readManifest().filter((r) => ['Button'].includes(r.component))) {"
hmut "the rows spec no longer measures containment" "rows.spec.ts runs the containment and the target-size checks on EVERY row" "gal/e2e/rows.spec.ts" "judgeContainment(await held(page))" "judgeContainment([])"
hmut "the rows spec no longer judges the click targets" "rows.spec.ts runs the containment and the target-size checks on EVERY row" "gal/e2e/rows.spec.ts" "judgeTargets(targets)" "judgeTargets([])"
hmut "the plugin's bundle check is removed" "rows-support-stub.ts: the resolve step refuses" "gal/rows-support-stub.ts" "generateBundle(_options, bundle) {" "generateBundleOff(_options, bundle) {"
hmut "the plugin no longer refuses a test-tree import" "rows-support-stub.ts: the resolve step refuses" "gal/rows-support-stub.ts" "return this.error(" "return this.warn("
hmut "a product name in a code comment" "no product name" "gal/src/routes.ts" "// The address of one row" "// A react-style address of one row"
hmut "a listing is no longer answered before the limit is derived (the sharded listing would be refused past the ceiling)" "names a listing \(--list\) as its own mode" "gal/e2e/support/time-limit.ts" "if (sel.listOnly) {" "if (false) {"
hmut "--list is no longer read as a listing" "names a listing \(--list\) as its own mode" "gal/e2e/support/time-limit.ts" "scan.options.some((o) => o.name === '--list')" "scan.options.some((o) => o.name === '--listx')"
hmut "the README section is removed" "design-system README has its '## Gallery' section" "README.md" "## Gallery (\`apps/gallery\`)" "## Galleries"
end_region; fi
# the wrapper headroom (finding: per-piece wrapper headroom) and the wrapper's own kill message
cfg_pre="$(sed -n "s/.*preflight\.ts', import\.meta\.url))\], { encoding: 'utf8', timeout: \([0-9_]*\) }.*/\1/p" "$gal/playwright.config.ts" | tr -d _)"
cfg_man="$(sed -n "s/.*scripts\/manifest\.ts', import\.meta\.url)), MANIFEST_PATH\], { encoding: 'utf8', timeout: \([0-9_]*\) }.*/\1/p" "$gal/playwright.config.ts" | tr -d _)"
if [[ "$cfg_pre" == "$((PREFLIGHT_S * 1000))" && "$cfg_man" == "$((MANIFEST_S * 1000))" && "$WRAP_HEADROOM_S" -ge $((TSC_S + PREFLIGHT_S + MANIFEST_S + WRAP_MARGIN_S)) && "$WRAP_MARGIN_S" -gt 0 ]]; then pass "wrapper headroom: ${WRAP_HEADROOM_S} s = type check ${TSC_S} + pre-flight ${PREFLIGHT_S} (the config's spawnSync timeout) + manifest ${MANIFEST_S} (the config's) + margin ${WRAP_MARGIN_S}, for the whole run and every piece"
else fail "wrapper headroom: the config's pre-flight/manifest timeouts are not the ones the headroom constant states" "config pre-flight '${cfg_pre:-none}' ms vs ${PREFLIGHT_S} s, manifest '${cfg_man:-none}' ms vs ${MANIFEST_S} s"; fi
# the wrapper's attribution is decided from the OUTPUT: with the runner's own global-limit line in it the runner's limit fired first and the run then hung; without it the phases before the limit ran long
WRAP_MSG_NOLIMIT="the wrapper stopped the run; the runner's limit had NOT fired"
WRAP_MSG_LIMIT="the runner's limit fired and the run did not exit afterwards; the wrapper stopped it"
wcase_nolimit() { ( WRAP_HEADROOM_S=1; WRAP_KILL_S=1; wrap_run 0 bash -c 'echo "phase output"; sleep 5' ); }
wcase_limit() { ( WRAP_HEADROOM_S=1; WRAP_KILL_S=1; wrap_run 0 bash -c 'echo "Error: Timed out waiting 360s for the entire test run"; sleep 5' ); }
if run_region wrap1; then
wo="$(wcase_nolimit)"; wrc=$?
if [[ $wrc -eq 124 && "$wo" == *"$WRAP_MSG_NOLIMIT"* && "$wo" != *"$WRAP_MSG_LIMIT"* && "$wo" == "phase output"* ]]; then pass "wrapper kill: a command that outlives the wrapper with no runner timeout line is stopped with status 124 and says the runner's limit had NOT fired; its output is kept: $(tail -n 1 <<<"$wo" | head -c 130)..."
else fail "wrapper kill: the suite's own timeout (runner's limit not fired) is not announced" "rc $wrc, output: $(head -c 300 <<<"$wo")"; fi
wo="$(wcase_limit)"; wrc=$?
if [[ $wrc -eq 124 && "$wo" == *"$WRAP_MSG_LIMIT"* && "$wo" != *"$WRAP_MSG_NOLIMIT"* && "$wo" == *"Timed out waiting 360s"* ]]; then pass "wrapper kill: a command that printed the runner's timeout line and then hung is stopped with status 124 and says the runner's limit fired and the run did not exit: $(tail -n 1 <<<"$wo" | head -c 130)..."
else fail "wrapper kill: the suite's own timeout (runner's limit fired, run hung) is not announced" "rc $wrc, output: $(head -c 300 <<<"$wo")"; fi
wmut_attr() { # <name> <sed expression over wrap_run>: the attribution mutant must change the text of at least one of the two cases
  local m a b
  m="$(declare -f wrap_run | sed "$2")"
  [[ "$m" != "$(declare -f wrap_run)" ]] || { fail "wrapper mutant '$1' did not change wrap_run"; return; }
  a="$( eval "$m"; wcase_nolimit )"; b="$( eval "$m"; wcase_limit )"
  if [[ "$a" != *"$WRAP_MSG_NOLIMIT"* || "$b" != *"$WRAP_MSG_LIMIT"* ]]; then pass "wrapper mutant '$1' is RED (control above GREEN): no-limit case says '$(tail -n 1 <<<"$a" | head -c 60)...', limit case says '$(tail -n 1 <<<"$b" | head -c 60)...'"
  else fail "wrapper mutant '$1' was not told apart"; fi
}
wmut_attr "the attribution reversed" 's/if is_runner_limit_line "\$o"/if ! is_runner_limit_line "$o"/'
wmut_attr "the recogniser not consulted" 's/if is_runner_limit_line "\$o"/if false/'
end_region; fi
# a child that IGNORES TERM (the ignore is inherited by what it execs): without -k the wrapper waits for it; with -k it is gone within limit + grace. The child would sleep 8 s; the wrapper's time is 2 s + grace 1 s, and the assertion is an upper bound of 7 s on a KILL (about 3 s in practice, 4 s of margin), never a wait for something to finish, so it cannot flake short of a host stalled for seconds; a child that survives is killed here
wwait_pid() { # <pid file>: prints the pid once the file holds one (bounded wait, 15 s: a helper that is slow to start under load is waited for, never read as absent); status 1 when it never did
  local i; for i in $(seq 1 150); do [[ -s "$1" ]] && { cat "$1"; return 0; }; sleep 0.1; done; return 1
}
wcase_term() { # prints "<rc> <seconds> <alive|gone|nopid>"; the child sleeps 9 s (a mutant without -k waits for all of it, a control is back in about 3, the bound is 8) and the wrapper's time is 2 s + grace 1 s: a KILL is back in about 3 s, the missing -k only after the child's 9 s, the bound (8 s, whole-second clock) sits between with 5 s of margin on the left
  local pf="$tmp/term-pid" t0=$SECONDS r pid alive=gone; rm -f "$pf"
  ( WRAP_HEADROOM_S=2; WRAP_KILL_S=1; wrap_run 0 bash -c 'echo $$ >"$1"; trap "" TERM; exec sleep 9' _ "$pf" ) >/dev/null; r=$?
  local s=$((SECONDS - t0))
  if pid="$(wwait_pid "$pf")"; then wrap_alive "$pid" && { alive=alive; kill -KILL "$pid" 2>/dev/null; }; else alive=nopid; fi
  echo "$r $s $alive"
}
if run_region term; then
read -r t_rc t_s t_alive < <(wcase_term)
if [[ "$t_rc" == 124 && "$t_alive" == gone && $t_s -lt 8 ]]; then pass "wrapper kill: a child that ignores TERM is killed after the grace (-k): status 124, gone, back in ${t_s} s with limit 2 + grace 1 (before: it kept the wrapper for the child's whole 9 s)"
else fail "wrapper kill: a TERM-ignoring child outlived the wrapper" "rc $t_rc, ${t_s} s, $t_alive"; fi
end_region; fi
if run_region termmut; then
m="$(declare -f wrap_run | sed 's/ -k "\$WRAP_KILL_S"//')"
if [[ "$m" != "$(declare -f wrap_run)" ]]; then read -r m_rc m_s m_alive < <(eval "$m"; wcase_term)
  if [[ "$m_alive" != nopid && ! ( "$m_rc" == 124 && "$m_alive" == gone && $m_s -lt 8 ) ]]; then pass "wrapper mutant 'timeout without -k' is RED (control above GREEN): rc $m_rc, ${m_s} s, $m_alive"; else fail "wrapper mutant 'timeout without -k' was not told apart" "rc $m_rc, ${m_s} s, $m_alive"; fi
else fail "wrapper mutant 'timeout without -k' did not change wrap_run"; fi
end_region; fi
# a process in its OWN session (a browser, the preview server) is not in timeout's group: the sweep stops it, scoped to this run's scratch directory; a process outside the scratch directory is left alone
# The helpers below are started BEFORE the wrapped command, in their own session, and the case waits (bounded, generous) for their pid file: a helper slow to start under load is waited for, never read as absent.
wspawn_scratch() { # <pid file>: a detached process whose command line holds the scratch directory (the pid file path); its pid goes to the file
  python3 -I -B -c 'import os,sys,time; os.setsid(); open(sys.argv[1],"w").write(str(os.getpid())); time.sleep(30)' "$1" </dev/null >/dev/null 2>&1 &
}
PV_TEST_PORT=47183   # a port nothing real uses: the hermetic cases never name the gallery's own, so they cannot meet a preview server of another session
wspawn_pv() { # <pid file> <working directory>: a detached process whose command line reads `vite preview ... --port <PV_TEST_PORT> --strictPort` and whose working directory is the one given; nothing run-specific in its command line (the pid file is only an argument of the launcher, gone with the exec)
  python3 -I -B -c 'import os,sys; os.setsid(); os.chdir(sys.argv[2]); open(sys.argv[1],"w").write(str(os.getpid())); os.execvp("sleep", ["node vite preview --outDir .e2e-out/gallery --host 127.0.0.1 --port " + sys.argv[3] + " --strictPort", "30"])' "$1" "$2" "$PV_TEST_PORT" </dev/null >/dev/null 2>&1 &
}
wcase_sweep() { # prints "<detached: alive|gone> <bystander: alive|gone>"
  local pf="$tmp/sweep-mark" d=gone b=gone dpid bpid
  rm -f "$pf"; sleep 20 & bpid=$!; wspawn_scratch "$pf"
  if dpid="$(wwait_pid "$pf")"; then
    ( WRAP_HEADROOM_S=1; WRAP_KILL_S=1; wrap_run 0 sleep 6 ) >/dev/null
    wrap_alive "$dpid" && { d=alive; kill -KILL "$dpid" 2>/dev/null; }   # wrap_alive: a zombie (reparented to a pid 1 that does not reap) is gone
  else d=nopid; fi
  kill -0 "$bpid" 2>/dev/null && { b=alive; kill -KILL "$bpid" 2>/dev/null; }; wait "$bpid" 2>/dev/null
  echo "$d $b"
}
wcase_pv() { # <with|without: the preview-port argument> <working directory of the fake preview server>: prints "<alive|gone|nopid>"
  local pf="$tmp/pv-mark.$RANDOM" pid st=gone a=()
  [[ "$1" == with ]] && a=(--preview-port="$PV_TEST_PORT")
  wspawn_pv "$pf" "$2"
  if pid="$(wwait_pid "$pf")"; then
    sleep 0.3   # the pid is written just before the exec that drops the launcher's own arguments (the pid file path, under the scratch directory): let the exec happen
    ( WRAP_HEADROOM_S=1; WRAP_KILL_S=1; wrap_run ${a[@]+"${a[@]}"} 0 sleep 6 ) >/dev/null
    wrap_alive "$pid" && { st=alive; kill -KILL "$pid" 2>/dev/null; }
  else st=nopid; fi
  echo "$st"
}
if run_region sweep; then
read -r s_d s_b < <(wcase_sweep)
if [[ "$s_d" == gone && "$s_b" == alive ]]; then pass "wrapper kill: a process in its own session whose command line holds the run's scratch directory is stopped by the wrapper-kill sweep, and an unrelated process is left alone"
else fail "wrapper kill: the sweep" "detached $s_d, bystander $s_b"; fi
m="$(declare -f wrap_run | sed 's/^\( *\)wrap_sweep\( .*\)\{0,1\};*$/\1:;/')"
if [[ "$m" != "$(declare -f wrap_run)" ]]; then read -r ms_d _ < <(eval "$m"; wcase_sweep)
  [[ "$ms_d" == alive ]] && pass "wrapper mutant 'the sweep not called' is RED (control above GREEN): the detached process is still alive" || fail "wrapper mutant 'the sweep not called' was not told apart" "detached $ms_d"
else fail "wrapper mutant 'the sweep not called' did not change wrap_run"; fi
# THE PORT IS NOT THE RUN. A process of ANOTHER session whose command line is `vite preview ... --port <port>` (the gallery's preview server on the same port) and whose working directory is OUTSIDE this run's scratch directory must survive the sweep: in a hermetic call (no preview-port argument: the six cases above), and even in a live call that names the port (the working directory is not this run's). A fake of the run's OWN preview server (working directory under the scratch directory) is stopped by a live call. The decoys use a port of this suite's own (PV_TEST_PORT), never the gallery's.
mkdir -p "$tmp/pvws/apps/gallery"
pv1="$(wcase_pv without /)"
if [[ "$pv1" == alive ]]; then pass "wrapper sweep: a same-port 'vite preview' process outside the scratch directory survives every hermetic wrapper call (no preview-port argument: the port is not looked at): $pv1"
else fail "wrapper sweep: a preview-server look-alike outside the scratch directory did not survive a hermetic wrapper call" "decoy $pv1"; fi
pv2="$(wcase_pv with /)"
if [[ "$pv2" == alive ]]; then pass "wrapper sweep: even a live call that names the port leaves a same-port 'vite preview' process whose working directory is outside the scratch directory alone: $pv2"
else fail "wrapper sweep: a same-port preview-server look-alike outside the scratch directory was stopped by a live call" "decoy $pv2"; fi
if [[ -d /proc/self/cwd ]]; then
  pv3="$(wcase_pv with "$tmp/pvws/apps/gallery")"
  if [[ "$pv3" == gone ]]; then pass "wrapper sweep: the run's own preview server (same port, working directory under the scratch directory) is stopped by a live call: $pv3"
  else fail "wrapper sweep: the run's own preview server look-alike was not stopped by a live call" "server $pv3"; fi
else skip "wrapper sweep: the run's own preview server is stopped by a live call" "no /proc: the working directory cannot be proven, so the sweep selects nothing by port here (Linux only; the live tier runs in the runner image)"; fi
# mutants: (1) the old rule (the port alone, for every call: the working-directory proof removed and the port always handed to the sweep) kills the decoy of a hermetic call; (2) the working-directory proof removed from a live call kills the decoy outside the scratch directory
m1w="$(declare -f wrap_run | sed 's/wrap_sweep "\$pv"/wrap_sweep "$PV_TEST_PORT"/')"; m1s="$(declare -f wrap_sweep | sed 's/ && wrap_cwd_in_scratch "\$pid"//')"
m2s="$m1s"
if [[ "$m1w" != "$(declare -f wrap_run)" && "$m1s" != "$(declare -f wrap_sweep)" ]]; then
  read -r mp1 < <(eval "$m1w"; eval "$m1s"; wcase_pv without /)
  [[ "$mp1" == gone ]] && pass "wrapper mutant 'the sweep selects by port alone, for every call' is RED (control above GREEN): the decoy outside the scratch directory was killed ($mp1)" || fail "wrapper mutant 'the sweep selects by port alone' was not told apart" "decoy $mp1"
  read -r mp2 < <(eval "$m2s"; wcase_pv with /)
  [[ "$mp2" == gone ]] && pass "wrapper mutant 'the working-directory proof removed from the port clause' is RED (control above GREEN): the decoy outside the scratch directory was killed by a live call ($mp2)" || fail "wrapper mutant 'the working-directory proof removed' was not told apart" "decoy $mp2"
else fail "wrapper mutant 'the sweep selects by port' did not change wrap_run or wrap_sweep"; fi
wo="$( wrap_run 5 echo fine )"; wrc=$?
if [[ $wrc -eq 0 && "$wo" == "fine" ]]; then pass "wrapper kill: a command inside the limit passes through unchanged (status 0, output as is, no wrapper line)"
else fail "wrapper kill: a fast command was altered" "rc $wrc, output: $(head -c 160 <<<"$wo")"; fi

end_region; fi
# ---- THE WRITE CHECK (the proof that nothing but the helpers writes), written once so the hermetic section proves it and the live section uses it
# patch1/gpatch/wrows/theme_rebuild append the workspace-relative path they change to $wlog; after a mutant's setup and mutation, and before its test runs, the files
# whose content differs from the baseline taken right after `restore` MUST EQUAL the logged set. The comparison covers every file of the workspace EXCEPT, by reason:
#   node_modules (every depth)    installed packages: the tier consumes them, but nothing in a mutant's reach edits them (a known limit: an edit there is not seen)
#   apps/gallery/.e2e-out         OUTPUT only: the config rewrites manifest.json when it loads and `vite build --outDir .e2e-out/gallery --emptyOutDir` rebuilds the app
#                                 from source before every server start (playwright.config.ts), so nothing a mutant leaves there is read
#   apps/gallery/.e2e-report      OUTPUT only: the json report and the artifacts the run writes (playwright.config.ts: reporter outputFile and outputDir); read only by this suite afterwards
# Everything else is compared, notably packages/theme/dist: it is an INPUT (apps/gallery/src/main.tsx imports the theme's `./css` export, which package.json maps to
# ./dist/theme.css, and every run bundles it). A raw write there is refused; the one sanctioned way to change it is theme_rebuild, which logs what the build changed.
# No other `dist`, coverage directory, test-results directory or *.tsbuildinfo is excluded: the tier creates none of them (tsc runs with noEmit), so they are compared by default.
snap_script="$tmp/snap.py"; snap_base="$tmp/base.snap"; wlog="$tmp/write.log"
cat >"$snap_script" <<'PYS'
import hashlib, os, sys
mode, ws, base = sys.argv[1:4]
SKIP_NAMES = {"node_modules"}
SKIP_PATHS = {"apps/gallery/.e2e-out", "apps/gallery/.e2e-report"}
def snap():
    d = {}
    for root, dirs, files in os.walk(ws):
        dirs[:] = [x for x in dirs if not (x in SKIP_NAMES or os.path.relpath(os.path.join(root, x), ws) in SKIP_PATHS)]
        for f in files:
            fp = os.path.join(root, f)
            try: d[os.path.relpath(fp, ws)] = hashlib.sha256(open(fp, "rb").read()).hexdigest()
            except OSError: d[os.path.relpath(fp, ws)] = "unreadable"
    return d
out = []
if mode == "save":
    open(base, "w").write("".join("%s\t%s\n" % kv for kv in sorted(snap().items())))
elif mode == "tree":   # tree <prefix>: "path<TAB>hash" for every file under the prefix
    out = ["%s\t%s" % kv for kv in sorted(snap().items()) if kv[0].startswith(sys.argv[4] + "/")]
else:
    old = dict(l.rstrip("\n").split("\t") for l in open(base))
    new = snap()
    changed = sorted(f for f in set(old) | set(new) if old.get(f) != new.get(f))
    if mode == "changed": out = changed
    else:   # unlogged <log>: changed and not in the log
        logged = set(l.strip() for l in open(sys.argv[4]))
        out = [f for f in changed if f not in logged]
print("SNAPSHOT-OK")   # first line, printed only when everything above ran: a crash or an empty output is never read as "nothing changed"
for l in out: print(l)
PYS
wcheck() { # <mode> <args>: the script's answer without its first line; FAILS when the script crashed or did not say SNAPSHOT-OK first (fail closed)
  local o rc=0
  o="$(python3 -I -B "$snap_script" "$@" 2>/dev/null)" || rc=$?
  [[ $rc -eq 0 && "${o%%$'\n'*}" == "SNAPSHOT-OK" ]] || return 1
  [[ "$o" == *$'\n'* ]] && printf '%s\n' "${o#*$'\n'}"
  return 0
}
wsnap() { wcheck save "$ws" "$snap_base" >/dev/null; }
apply_mutant() { # <setup> <mutation>: restore, baseline, setup, mutation, then the write check; 0 = the test may run; else 1 with the reason in $apply_err
  local setup="$1" mutation="$2" f
  restore
  wsnap || { apply_err="the write check could not take its snapshot"; return 1; }
  : >"$wlog"
  apply_err="$($setup 2>&1)" || { apply_err="the setup failed: $apply_err"; return 1; }
  apply_err="$($mutation 2>&1)" || { apply_err="the patch changed nothing or failed: $(head -c 240 <<<"$apply_err")"; return 1; }
  f="$(wcheck unlogged "$ws" "$snap_base" "$wlog")" || { apply_err="the write check could not take its snapshot"; return 1; }
  f="$(head -n 1 <<<"$f")"
  [[ -z "$f" ]] || { apply_err="mutant changed $f outside the patch helpers: every change goes through patch1/gpatch so its anchor is declared and checked"; return 1; }
  return 0
}
restored_clean() { # after restore: nothing differs from the baseline taken before the mutant; fails closed when the snapshot cannot be taken
  local c
  c="$(wcheck changed "$ws" "$snap_base")" || return 1
  [[ -z "$c" ]]
}
theme_rebuild() { # the ONE sanctioned write under packages/theme/dist: run the theme's build, then log every file under it that the build changed (so the comparison stays exact)
  local pre post
  pre="$(wcheck tree "$ws" "$snap_base" packages/theme/dist)" || return 1
  (cd "$ws" && timeout 60 pnpm --filter @ds-scope/theme run build >/dev/null 2>&1) || return 1
  post="$(wcheck tree "$ws" "$snap_base" packages/theme/dist)" || return 1
  [[ -n "$post" ]] || return 1
  comm -3 <(sort <<<"$pre") <(sort <<<"$post") | sed 's/^\t//' | cut -f1 | sort -u >>"$wlog"
}

# the write check, proved on a small tree with the real functions (a fake pnpm stands in for the theme's build)
wfx() { # a fresh fixture workspace in $ws, with the write log and the baseline fresh
  ws="$(mktemp -d "$tmp/wfx.XXXXXX")"
  mkdir -p "$ws/packages/theme/dist" "$ws/packages/ui/src" "$ws/packages/new/dist" "$ws/apps/gallery/dist" "$ws/apps/gallery/.e2e-out" "$ws/apps/gallery/.e2e-report" "$ws/node_modules/x" "$ws/packages/ui/node_modules/y"
  echo ".a{inline-size:2.5rem}" >"$ws/packages/theme/dist/theme.css"; echo "a" >"$ws/packages/ui/src/a.css"; echo "n" >"$ws/packages/new/dist/q.css"
  echo "g" >"$ws/apps/gallery/dist/g.js"; echo "o" >"$ws/apps/gallery/.e2e-out/m.json"; echo "r" >"$ws/apps/gallery/.e2e-report/r.json"; echo "m" >"$ws/node_modules/x/i.js"; echo "m" >"$ws/packages/ui/node_modules/y/i.js"
  : >"$wlog"
}
mkdir -p "$tmp/fakebin"
cat >"$tmp/fakebin/pnpm" <<'SH'
#!/bin/sh
# stands in for the theme's build: rewrites theme.css and adds a file (FAKE_BUILD=extra: adds the file only)
[ "${FAKE_BUILD:-}" = extra ] || echo ".a{inline-size:1rem}" >packages/theme/dist/theme.css
echo "m" >packages/theme/dist/theme.css.map
SH
chmod +x "$tmp/fakebin/pnpm"
restore() { :; }
f_ok() { echo "b" >>"$ws/packages/ui/src/a.css" && echo "packages/ui/src/a.css" >>"$wlog"; }
f_rawdist() { echo ".a{inline-size:1rem}" >"$ws/packages/theme/dist/theme.css"; }
f_rawnew() { echo "x" >>"$ws/packages/new/dist/q.css"; }
f_rawgal() { echo "x" >>"$ws/apps/gallery/dist/g.js"; }
f_excluded() { echo "x" >>"$ws/node_modules/x/i.js"; echo "x" >>"$ws/packages/ui/node_modules/y/i.js"; echo "x" >>"$ws/apps/gallery/.e2e-out/m.json"; echo "x" >>"$ws/apps/gallery/.e2e-report/r.json"; }
f_rebuild() { PATH="$tmp/fakebin:$PATH" theme_rebuild; }
f_rawthenrebuild() { f_rawdist && FAKE_BUILD=extra PATH="$tmp/fakebin:$PATH" theme_rebuild; }
wf_expect() { # <name> <mutation> <accepted|refused> <message regex>: the verdict of apply_mutant on a fresh fixture
  local name="$1" want="$3" rc=0
  wfx; apply_mutant : "$2" || rc=$?
  if [[ "$want" == accepted && $rc -eq 0 ]] || { [[ "$want" == refused && $rc -ne 0 ]] && grep -Eq "$4" <<<"$apply_err"; }; then pass "write check (fixture): $name: $want"
  else fail "write check (fixture): $name was not $want" "rc=$rc; $(head -c 200 <<<"$apply_err" | tr '\n' ' ')"; fi
}
wf_all() { # the scenario set; prints one verdict token per line, so a mutant of the check can be compared with the real one
  local m rc
  for m in f_ok f_rawdist f_rawnew f_rawgal f_excluded f_rebuild f_rawthenrebuild; do wfx; rc=0; apply_mutant : "$m" || rc=$?; echo "$m $rc"; done
}
if run_region write; then
WF_OK='\.'
wf_expect "a declared change" f_ok accepted "$WF_OK"
wf_expect "a raw write under packages/theme/dist (the file the tier reads)" f_rawdist refused "changed packages/theme/dist/theme.css outside the patch helpers"
wf_expect "a raw write under a NEW package's dist (path-anchored exclusions)" f_rawnew refused "changed packages/new/dist/q.css outside the patch helpers"
wf_expect "a raw write under the gallery's own dist (not the tier's output directory)" f_rawgal refused "changed apps/gallery/dist/g.js outside the patch helpers"
wf_expect "writes under node_modules, .e2e-out and .e2e-report (output only or out of reach)" f_excluded accepted "$WF_OK"
wf_expect "the sanctioned theme rebuild (rewrites theme.css, adds a file)" f_rebuild accepted "$WF_OK"
wf_expect "a raw write under packages/theme/dist followed by a rebuild that does not touch that file" f_rawthenrebuild refused "changed packages/theme/dist/theme.css outside the patch helpers"
wfx; f_rebuild; grep -qx "packages/theme/dist/theme.css" "$wlog" && grep -qx "packages/theme/dist/theme.css.map" "$wlog" && pass "write check (fixture): theme_rebuild logs the changed and the added file under packages/theme/dist" || fail "write check (fixture): theme_rebuild's log" "$(tr '\n' ' ' <"$wlog")"
# a snapshot script that crashes, one that prints nothing, one that answers without the sentinel: the mutant is refused and the restored tree is not called clean
sv_snap="$snap_script"
for kind in "raise SystemExit('boom')" "pass" "print('x')"; do
  snap_script="$tmp/badsnap.py"; echo "$kind" >"$snap_script"
  wfx; rc=0; apply_mutant : f_ok || rc=$?; rc2=0; restored_clean || rc2=$?
  if [[ $rc -ne 0 && $rc2 -ne 0 && "$apply_err" == "the write check could not take its snapshot" ]]; then pass "write check (fixture): a snapshot script that does \`$kind\` refuses the mutant and the restored tree is not clean ($apply_err)"
  else fail "write check (fixture): a snapshot script that does \`$kind\` was accepted" "rc=$rc rc2=$rc2 $apply_err"; fi
done
snap_script="$sv_snap"
wfx; apply_mutant : f_ok; restored_clean && fail "write check (fixture): restored_clean calls a changed tree clean" || pass "write check (fixture): restored_clean sees the declared change still on the tree"
# mutants of the check itself; the control (the unmutated check gives the expected verdicts) comes first
wf_want="$(wf_all)"
wmut() { # <name> <snap | funcs> <sed expression>: the mutated check must give DIFFERENT verdicts from the real one (on the scenarios or on a bad snapshot script)
  local name="$1" what="$2" sedx="$3" got
  sed -n '/^wcheck() {/,/^theme_rebuild() {/p' "$0" | sed '$d' >"$tmp/orig.sh"
  got="$(
    if [[ "$what" == snap ]]; then sed -E "$sedx" "$snap_script" >"$tmp/mut.py"; cmp -s "$snap_script" "$tmp/mut.py" && { echo "NOCHANGE"; exit 0; }; snap_script="$tmp/mut.py"
    else sed -E "$sedx" "$tmp/orig.sh" >"$tmp/mut.sh"; cmp -s "$tmp/orig.sh" "$tmp/mut.sh" && { echo "NOCHANGE"; exit 0; }; . "$tmp/mut.sh"; fi
    wf_all
    for kind in "raise SystemExit('boom')" "pass" "print('x')"; do
      sv="$snap_script"; snap_script="$tmp/badsnap.py"; echo "$kind" >"$snap_script"; wfx; rc=0; apply_mutant : f_ok || rc=$?; echo "bad $rc"; snap_script="$sv"
    done)"
  if [[ "$got" == NOCHANGE ]]; then fail "write check mutant: $name: the sed changed nothing"
  elif [[ "$got" != "$wf_want"$'\nbad 1\nbad 1\nbad 1' ]]; then pass "write check mutant: $name: RED (differs from the real verdicts: $(diff <(echo "$wf_want"$'\nbad 1\nbad 1\nbad 1') <(echo "$got") | grep '^>' | tr '\n' ' ' | head -c 90))"
  else fail "write check mutant: $name: the check still gave the real verdicts" "$(tr '\n' ' ' <<<"$got" | head -c 200)"; fi
}
if [[ "$wf_want" == *"f_rawdist 1"* && "$wf_want" == *"f_rawnew 1"* && "$wf_want" == *"f_ok 0"* && "$wf_want" == *"f_rebuild 0"* ]]; then
  wmut "the exclusion is widened back to any directory named dist" snap 's/SKIP_NAMES = \{"node_modules"\}/SKIP_NAMES = {"node_modules", "dist"}/'
  wmut "the sentinel is not required (a silent snapshot is accepted)" funcs 's/== "SNAPSHOT-OK"/!= "ZZ"/'
  wmut "the fail-closed branch of apply_mutant is removed" funcs 's/ \|\| \{ apply_err="the write check could not take its snapshot"; return 1; \}/ || true/'
else fail "write check mutants: the control (the real check's verdicts) is not as expected" "$(tr '\n' ' ' <<<"$wf_want")"; fi
unset ws; unset -f restore
end_region; fi

if run_region live; then
# ---- live section
if [[ -z "${GALLERY_LIVE:-}" ]]; then
  skip "live section (install, type check, unit tests, the tier, mutants)" "GALLERY_LIVE is not set; the default run is hermetic"
elif ! command -v node >/dev/null 2>&1 || ! command -v pnpm >/dev/null 2>&1; then
  skip "live section" "node or pnpm not found"
elif [[ "$(id -u)" == "0" ]]; then
  skip "live section" "running as root: the browser must run as a non-root user (the official image provides one)"
else
  browsers="${PLAYWRIGHT_BROWSERS_PATH:-}"
  if [[ -z "$browsers" ]]; then
    for browsers in "$orig_home/.cache/ms-playwright" /ms-playwright; do [[ -d "$browsers" ]] && break; done
  fi
  if [[ -z "$(find "$browsers" -maxdepth 1 -name 'chromium*' 2>/dev/null | head -n 1)" ]]; then
    skip "live section" "no browser build under $browsers: run this inside the official image; the suite never downloads a browser"
  else
    export PLAYWRIGHT_BROWSERS_PATH="$browsers" PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
    ws="$tmp/ws"; mkdir -p "$ws/packages" "$ws/apps" "$tmp/pnpmhome"
    export PNPM_HOME="$tmp/pnpmhome" npm_config_cache="$tmp/cache" npm_config_store_dir="$tmp/store" CI=true
    live_start=$SECONDS
    cp "$root_mod/package.json" "$root_mod/tsconfig.base.json" "$root_mod/pnpm-workspace.yaml" "$ws/"
    for p in tokens theme ui; do cp -R "$ds_mod/packages/$p" "$ws/packages/$p"; done
    cp -R "$gal" "$ws/apps/gallery"; g="$ws/apps/gallery"
    ins="$(cd "$ws" && NODE_OPTIONS="--dns-result-order=ipv4first --no-network-family-autoselection" timeout 250 pnpm install --ignore-scripts 2>&1 | tail -n 3)"
    if [[ ! -d "$g/node_modules" ]]; then fail "live: pnpm install" "$(tr '\n' ' ' <<<"$ins" | head -c 240)"
    else
      pass "live: pnpm install --ignore-scripts into a scratch workspace of the design-system alone (strict catalog, strict peers, no web-react)"
      installed="$(cd "$g" && timeout 60 pnpm exec playwright --version 2>&1 | tail -n 1)"
      [[ "$installed" == "Version $runner_pin" ]] && pass "live: the installed runner is $runner_pin (the image's version)" || fail "live: installed runner version" "$installed"
      o="$(cd "$ws" && timeout 120 pnpm --dir apps/gallery run typecheck 2>&1 | tail -n 5)"
      [[ -z "$(grep -E 'error TS' <<<"$o")" ]] && pass "live: the gallery type check is clean" || fail "live: gallery typecheck" "$(grep -E 'error TS' <<<"$o" | head -n 2 | head -c 240)"
      o="$(cd "$ws" && NO_COLOR=1 timeout 120 pnpm --dir apps/gallery run test 2>&1)"; rc=$?
      o="$(sed 's/\x1b\[[0-9;]*m//g' <<<"$o")" # the runner may colour its summary whatever the environment says
      if [[ $rc -eq 0 && "$o" =~ Tests[^0-9]*([0-9]+)\ passed ]]; then pass "live: the gallery unit tests pass (${BASH_REMATCH[1]} tests: routes, discovery, verdicts, the known-failure list)"; else fail "live: gallery unit tests" "rc=$rc $(tail -n 5 <<<"$o" | head -c 240)"; fi

      # behaviour mutant: the page registry drops one section's list, so the docs page registry test (docs-pages.test.ts) must go RED; control GREEN first
      pg="$g/src/docs/pages.ts"; cp "$pg" "$tmp/pages.bak"
      o="$(cd "$ws" && NO_COLOR=1 timeout 120 pnpm --dir apps/gallery exec vitest run test/docs-pages.test.ts 2>&1)"; rc=$?
      if [[ $rc -ne 0 ]]; then fail "live: docs registry control (unmutated) is not green" "$(tail -n 3 <<<"$o" | head -c 240)"
      else
        sed '/^  \.\.\.PATTERN_PAGES,$/d' "$tmp/pages.bak" > "$pg"
        if cmp -s "$pg" "$tmp/pages.bak"; then fail "live: docs registry mutant: the patch did not change pages.ts"
        else
          o="$(cd "$ws" && NO_COLOR=1 timeout 120 pnpm --dir apps/gallery exec vitest run test/docs-pages.test.ts 2>&1)"; rc=$?
          o="$(sed 's/\x1b\[[0-9;]*m//g' <<<"$o")"
          [[ $rc -ne 0 ]] && grep -Eq "(FAIL|×).*is exactly each section's overview" <<<"$o" && pass "live: docs registry mutant: a section's page list dropped from pages.ts turns the registry test RED (control GREEN)" || fail "live: docs registry mutant: not RED in the expected test" "$(tail -n 3 <<<"$o" | head -c 240)"
        fi
        cp "$tmp/pages.bak" "$pg"
      fi

      gr="./e2e/support/guard-reporter.ts"
      pw_path="$g/node_modules/.bin:$PATH"
      sel() { (cd "$g" && PATH="$pw_path" timeout 150 playwright test --reporter=list,"$gr" "$@" 2>&1); }
      # the expected count of tests and the rows come from the ONE spec table (constants.ts, parsed by tier_union.py) and the manifest: this suite has no formula of its own
      expected_tests() { python3 -I -B "$union_script" --constants="$g/e2e/support/constants.ts" --count "$g/.e2e-out/manifest.json"; }
      # The tier is run THE WAY THE ROOT'S CI JOB RUNS IT (from the workspace root, the unit's own prepare script, then its own e2e script) as ONE piece when the limit derived from its size
      # fits the ceiling (e2e/support/time-limit.ts), and PER BROWSER PROJECT, one after the other and each under its own derived limit, when it does not or when GALLERY_TIER_SHARDED is set:
      # EACH PIECE IS BOUNDED BY ITS OWN derived limit: a host slower than the per-test budget is red on time in either mode (a measured sharded run went red on time alone, piece narrow-dark). Sharding keeps the tier
      # startable past the ceiling and lets CI run the pieces in parallel; it does not make a slow host green. The pieces are the runner's own partition (--project); no limit is passed on a command line (the config is the
      # one place for them). Whatever the mode, the tests that ran must be exactly the manifest's set: ONE call of tier_judge (tier_union.py) after the branches judges the reports of the run, a whole run being ONE piece and a
      # sharded one having one per project, and a piece that did not finish fails the case by name.
      limit_script="$tmp/limit.mjs"
      cat >"$limit_script" <<'JSL'
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
// <gallery dir> [project...]: the number of tests the module's own arithmetic gives for the selection, and its derived limit in ms (-1 when the tier refuses: outgrown one run)
// <gallery dir> --meta: the spec table and the first test count the ceiling refuses, as JSON (the suite compares them with what it parsed from the text)
// <gallery dir> --plan <runner arguments...>: the tests, the limit in ms and the mode the module's planFor gives for that command line
const [g, ...selected] = process.argv.slice(2);
const { PROJECT_DEFS, SPEC_PROJECTS, SPEC_TABLE } = await import(pathToFileURL(`${g}/e2e/support/constants.ts`).href);
const { testsFor, limitFor, planFor, largestSingleRunTests } = await import(pathToFileURL(`${g}/e2e/support/time-limit.ts`).href);
const rows = JSON.parse(readFileSync(`${g}/.e2e-out/manifest.json`, 'utf8')).rows.length;
const names = PROJECT_DEFS.map((p) => p.name);
if (selected[0] === '--meta') {
  console.log(JSON.stringify({ specs: SPEC_TABLE, trips: largestSingleRunTests() + 1 }));
} else if (selected[0] === '--plan') {
  // the SAME inputs the config passes to planFor (playwright.config.ts): the manifest's rows, the tier's projects and spec table, the command line, the environment's limit override and PWDEBUG
  let plan;
  try { plan = planFor(rows, names, SPEC_PROJECTS, selected.slice(1), process.env.E2E_GLOBAL_TIMEOUT_MS, process.env.PWDEBUG, () => {}); } catch { plan = undefined; }
  console.log(plan === undefined ? 'REFUSED' : `${plan.tests} ${plan.ms} ${plan.mode}`);
} else {
  const tests = testsFor(rows, names, SPEC_PROJECTS, selected);
  let ms = -1;
  try { ms = limitFor(tests, undefined).ms; } catch { ms = -1; }
  console.log(tests, ms);
}
JSL
      t0=$SECONDS
      prep="$(cd "$ws" && timeout 60 pnpm --dir apps/gallery run e2e:prepare 2>&1)"; prep_rc=$?
      lst="$(cd "$g" && PATH="$pw_path" timeout 60 playwright test --list 2>&1)"   # loads the config: the manifest is written before any refusal, so it exists either way
      read -r want nrows < <(expected_tests)
      read -r cfg_tests cfg_ms < <(cd "$g" && PATH="$pw_path" timeout 30 node "$limit_script" "$g" 2>/dev/null)
      tier_sharded=0; [[ -n "${GALLERY_TIER_SHARDED:-}" || "${cfg_ms:-}" == "-1" ]] && tier_sharded=1
      [[ "${cfg_tests:-}" == "$want" ]] && pass "live: the config's own count of the tier's tests (time-limit.ts) is the count computed from the manifest and the one spec table ($want)" || fail "live: the config's count of the tier's tests differs from the manifest's" "config ${cfg_tests:-none}, manifest $want"
      # the one table: what the module exports must be what this suite parsed from its text (the hermetic run has no node and trusts the parse), and the count at which the ceiling trips the same
      meta="$(cd "$g" && PATH="$pw_path" timeout 30 node "$limit_script" "$g" --meta 2>/dev/null)"
      mp="$(python3 -I -B "$union_script" --constants="$g/e2e/support/constants.ts" --specs-json 2>&1)"
      hr_piece_live="$(hr_flag "$g/e2e/shards")"
      hr_line="$(python3 -I -B "$union_script" --constants="$g/e2e/support/constants.ts" --headroom "$g/e2e/support/time-limit.ts" "$nrows" $hr_piece_live 2>&1)"
      if python3 -I -B - "$meta" "$mp" "$hr_line" <<'PY'
import json, re, sys
meta = json.loads(sys.argv[1]); parsed = json.loads(sys.argv[2])
m = re.search(r"the ceiling trips at ([0-9]+) tests", sys.argv[3])
sys.exit(0 if meta["specs"] == parsed and m and int(m.group(1)) == meta["trips"] else 1)
PY
      then pass "live: the spec table the module exports equals the one this suite parsed from its text, and the count at which the ceiling trips is the same ($(sed 's/^HEADROOM [A-Z]*: //; s/; .*//' <<<"$hr_line"))"
      else fail "live: the module's spec table or ceiling count differs from what the suite parsed from the text" "$(head -c 300 <<<"$hr_line")"; fi
      case "$hr_line" in
        "HEADROOM OK"*) pass "live: the tier's headroom (manifest count): ${hr_line#HEADROOM OK: }";;
        "HEADROOM WARN"*) echo "WARN the tier is within 10% of the ceiling at which it must be sharded: ${hr_line#HEADROOM WARN: }"; pass "live: the tier's headroom is read (WARN printed above, not a failure)";;
        *) fail "live: the tier's headroom" "$hr_line";;
      esac
      piece_args=(); report_files=(); piece_bad=0; speed_args=(); piece_summary=""; listed_sum=0; tier_ran=0
      rm -f "$g/.e2e-out/applied-limit.json"
      if [[ $prep_rc -ne 0 ]]; then
        out="$prep"; rc=$prep_rc
        fail "live: pnpm e2e:prepare" "$(tier_failure_text "$out" "$rc" "$want" "$orig_tmpdir/ds-gallery-tier-$$.log" "")"
      elif [[ $tier_sharded -eq 0 ]]; then
        e0=$SECONDS
        out="$(cd "$ws" && wrap_run --preview-port="$WRAP_PORT" $((cfg_ms / 1000)) pnpm --dir apps/gallery run e2e)"; rc=$?
        tier_secs=$((SECONDS - t0)); tier_ran=1
        summary="$(grep -E '^ *[0-9]+ passed' <<<"$out" | tail -n 1 | sed 's/^ *//')"
        if [[ $rc -eq 0 && "$summary" =~ ^$want\ passed && -z "$(grep -E '[0-9]+ (failed|skipped|flaky|did not run)' <<<"$out")" ]]; then
          pass "live: e2e:prepare then e2e (type check, then the tier), as the root runs them, is green as ONE piece: $summary = the count computed from the manifest ($nrows rows); ${tier_secs}s wall (limit $((cfg_ms / 1000)) s) on this machine including the stylesheet and app builds"
        else
          # The FULL output is saved (a failing tier used to show only its first error, which hid 35 of 36 failures), and the failing test titles are listed, one per line.
          tier_log="$orig_tmpdir/ds-gallery-tier-$$.log"; printf '%s\n' "$out" >"$tier_log"
          titles="$(tier_failed_titles "$out")"; nfail=0; [[ -n "$titles" ]] && nfail="$(wc -l <<<"$titles" | tr -d ' ')"
          fail "live: pnpm e2e" "$(tier_failure_text "$out" "$rc" "$want" "$tier_log" "$([[ $nfail -gt 0 ]] && echo "$nfail")")"
          if [[ $nfail -gt 0 ]]; then head -n 60 <<<"$titles" | sed 's/^/       failing: /'; [[ $nfail -gt 60 ]] && echo "       … and $((nfail - 60)) more"; fi
        fi
        listed="$(tail -n 1 <<<"$lst" | sed -n 's/^Total: \([0-9]*\) tests.*/\1/p')"
        [[ "$listed" == "$want" ]] && pass "live: the tier lists its tests (${lst##*$'\n'}) and that is the count computed from the manifest" || fail "live: the runner lists a different count than the manifest's" "listed ${listed:-none}, manifest $want"
        applied="$(sed -n 's/^{"ms":\([0-9]*\),.*"mode":"\([a-z]*\)".*/\1 \2/p' "$g/.e2e-out/applied-limit.json" 2>/dev/null)"
        [[ "$applied" == "$cfg_ms derived" ]] && pass "live: the limit the config APPLIED to the run (applied-limit.json, written by the config from its own command line) is the derived one: $cfg_ms ms" || { piece_bad=1; fail "live: the limit the config applied is not the derived one" "applied '${applied:-none}', derived '$cfg_ms derived'"; }
        report_files=("$g/.e2e-report/results.json"); cp "$g/.e2e-report/results.json" "$tmp/piece-all.json" 2>/dev/null
        piece_args=("all=$tmp/piece-all.json"); speed_args=("all=$tmp/piece-all.json:$((SECONDS - e0)):$cfg_ms")
      else
        tier_ran=1
        tsc_o="$(cd "$ws" && timeout $TSC_S pnpm --dir apps/gallery exec tsc -p e2e/tsconfig.json 2>&1)" && pass "live: the tier's type check is clean (sharded run: once, before the pieces)" || fail "live: the tier's type check" "$(head -c 240 <<<"$tsc_o" | tr '\n' ' ')"
        for proj in $(cat "$g/e2e/shards"); do   # the SHARDS FILE is the one source of the pieces: it is what the monorepo's CI runs, and the hermetic rule keeps it equal to the table's projects (a piece the file lacks would also be missing from the union judged below)
          read -r pwant _ < <(python3 -I -B "$union_script" --constants="$g/e2e/support/constants.ts" --count "$g/.e2e-out/manifest.json" "$proj")
          read -r _ pms < <(cd "$g" && PATH="$pw_path" timeout 30 node "$limit_script" "$g" "$proj" 2>/dev/null)
          pl="$(cd "$g" && PATH="$pw_path" timeout 60 playwright test --list --project="$proj" 2>&1 | tail -n 1 | sed -n 's/^Total: \([0-9]*\) tests.*/\1/p')"
          [[ "$pl" == "$pwant" ]] || { fail "live: the runner lists a different count for the piece $proj than the manifest's" "listed ${pl:-none}, manifest $pwant"; piece_bad=1; }
          listed_sum=$((listed_sum + ${pl:-0}))
          rm -f "$g/.e2e-report/results.json" "$g/.e2e-out/applied-limit.json"; p0=$SECONDS
          pout="$(cd "$ws" && wrap_run --preview-port="$WRAP_PORT" $(( ${pms:-600000} / 1000)) pnpm --dir apps/gallery run e2e "--project=$proj")"; prc=$?   # the CI form: the argument is appended to the unit's e2e script (its type check runs per piece, as in CI)
          [[ -f "$g/.e2e-report/results.json" ]] && cp "$g/.e2e-report/results.json" "$tmp/piece-$proj.json"
          piece_args+=("$proj=$tmp/piece-$proj.json"); report_files+=("$tmp/piece-$proj.json"); speed_args+=("$proj=$tmp/piece-$proj.json:$((SECONDS - p0)):${pms:-600000}")
          applied="$(sed -n 's/^{"ms":\([0-9]*\),.*"mode":"\([a-z]*\)".*/\1 \2/p' "$g/.e2e-out/applied-limit.json" 2>/dev/null)"
          if [[ "$applied" != "$pms derived" ]]; then piece_bad=1; fail "live: piece $proj: the limit the config APPLIED (applied-limit.json) is not the derived one" "applied '${applied:-none}', derived '$pms derived'"; fi
          tier_summary "$pout"
          if [[ $prc -eq 0 ]] && tier_finished "$pout" "$pwant" && [[ $t_passed -eq $pwant && $t_failed -eq 0 && $t_flaky -eq 0 && $t_skipped -eq 0 ]]; then
            piece_summary="$piece_summary $proj:$t_passed/$((SECONDS - p0))s(limit ${applied%% *} ms)"
          else
            piece_bad=1; tier_log="$orig_tmpdir/ds-gallery-tier-$$-$proj.log"; printf '%s\n' "$pout" >"$tier_log"
            ptitles="$(tier_failed_titles "$pout")"; pn=0; [[ -n "$ptitles" ]] && pn="$(wc -l <<<"$ptitles" | tr -d ' ')"
            fail "live: pnpm e2e, piece $proj" "$(tier_failure_text "$pout" "$prc" "$pwant" "$tier_log" "$([[ $pn -gt 0 ]] && echo "$pn")")"
            if [[ $pn -gt 0 ]]; then head -n 30 <<<"$ptitles" | sed 's/^/       failing: /'; fi
          fi
        done
        # the runner's OWN full listing of the whole tier must be the manifest's count too: the pieces above sum only the projects NAMED in the shards file, so a project that exists at run time (a side-effect import adds it) and is in no shard would otherwise pass in sharded mode.
        # The plain `--list` is that listing, and it works for a tier that NEEDS sharding too (past the ceiling): the limit module names a listing (`--list`, which runs no browser and no test) as its own mode, gives it the ceiling and never refuses it
        # (time-limit.ts planFor, mode listing; held by its unit tests and their mutants below). It lists every project the runner knows, the table's or not.
        lst_all="$(cd "$g" && PATH="$pw_path" timeout 60 playwright test --list 2>&1)"
        full_listed="$(tail -n 1 <<<"$lst_all" | sed -n 's/^Total: \([0-9]*\) tests.*/\1/p')"
        [[ "$full_listed" == "$want" ]] && pass "live: sharded: the runner's full listing of the whole tier (${lst_all##*$'\n'}) is the count computed from the manifest, so no project exists at run time outside the table and the shards" || { piece_bad=1; fail "live: sharded: the runner's full listing differs from the manifest's count (a project in no shard?)" "listed ${full_listed:-none}, manifest $want"; }
        tier_secs=$((SECONDS - t0))
        [[ $piece_bad -eq 0 && $listed_sum -eq $want ]] && pass "live: the tier, SHARDED per browser project (each piece under the limit the config applied, which is its own derived one), has every piece green and the runner's listed counts add up to the manifest's ($want):$piece_summary" || fail "live: a piece of the sharded tier was not green, was not run under its derived limit, or the listed counts do not add up" "pieces listed $listed_sum of $want"
      fi
      # ---- the judgment of the run: ONE path for both modes (a whole run is one piece named all, a sharded one has a piece per project): the tests that ran must be exactly the manifest's set
      if [[ $tier_ran -eq 1 ]]; then
        uo="$(tier_judge "$g/e2e/support/constants.ts" "$g/.e2e-out/manifest.json" "$want" "${piece_args[@]}" 2>&1)"; urc=$?   # JUDGE
        if [[ $urc -eq 0 ]]; then pass "live: the tests that ran ($([[ $tier_sharded -eq 1 ]] && echo "${#piece_args[@]} pieces, sharded" || echo "one piece, the whole tier")) are exactly the manifest's set: $uo ($nrows rows; ${tier_secs}s wall in all)"
        else fail "live: the tests that ran are not exactly the manifest's set" "$uo"; fi
        # the speed of the run: the mean duration of a test (from the reports) and the share of the limit used; a WARNING from 1.5 x the quiet mean, never a failure on speed (the time limit is the hard bound: tier_union.py)
        so="$(python3 -I -B "$union_script" --constants="$g/e2e/support/constants.ts" --speed "${speed_args[@]}" 2>&1)"
        case "$so" in
          "SPEED OK"*) pass "live: the tier's speed is within its warning figure: ${so#SPEED OK: }";;
          "SPEED WARN"*) echo "WARN the tier is slower than 1.5 x the quiet figure: ${so#SPEED WARN: }"; pass "live: the tier's speed is read (WARN printed above, not a failure): ${so#SPEED WARN: }";;
          *) fail "live: the speed figure could not be read (the reports hold no test)" "$so";;
        esac
      fi
      # command lines of other shapes: the project given in another case or with a wildcard, fewer workers. A `--list` of the shape goes through the config's own wiring and is a LISTING for the module (mode listing, the ceiling, never refused):
      # the runner's own count of the listed tests must be the one the config sized (so the config resolves a selection the way the runner does) and the applied-limit file must say listing. WHAT LIMIT the line would get as a run is
      # asked of the module's own plan for the line WITHOUT --list (`--plan`, no runner; it passes planFor the same inputs the config does, the environment's limit override and PWDEBUG included) and it must EQUAL the plan
      # computed independently by tier_union.py --plan from the constants and the spec table, for the shape's stated workers, repeats, mode and projects (the ms and the mode are compared, not only printed).
      # Each shape: <command line>|<workers>|<repeats>|<mode>|<the tier's projects it selects, empty = the whole tier>
      for shape_row in "--project=WIDE|2|1|derived|wide" "--project=NARROW*|2|1|derived|narrow narrow-dark" "--workers=1 --project=Wide|1|1|scaled|wide" "-j1|1|1|scaled|" "--project narrow wide|2|1|derived|narrow wide" "--workers=50%|2|1|ceiling|" "--output out --project=wide|2|1|derived|wide"; do
        IFS='|' read -r shape sh_w sh_r sh_mode sh_proj <<<"$shape_row"
        rm -f "$g/.e2e-out/applied-limit.json"; read -ra sh_args <<<"$shape"; read -ra sh_projs <<<"$sh_proj"
        tl="$(cd "$g" && PATH="$pw_path" timeout 60 playwright test --list "${sh_args[@]}" 2>&1 | tail -n 1 | sed -n 's/^Total: \([0-9]*\) tests.*/\1/p')"
        a_mt="$(sed -n 's/^{"ms":[0-9]*,"derivedMs":[0-9]*,"tests":\([0-9]*\),.*"mode":"\([a-z]*\)".*/\2 \1/p' "$g/.e2e-out/applied-limit.json" 2>/dev/null)"
        p_got="$(cd "$g" && PATH="$pw_path" timeout 30 node "$limit_script" "$g" --plan "${sh_args[@]}" 2>/dev/null)"
        p_exp="$(python3 -I -B "$union_script" --constants="$g/e2e/support/constants.ts" --plan "$g/e2e/support/time-limit.ts" "$g/.e2e-out/manifest.json" "$sh_w" "$sh_r" "$sh_mode" "${sh_projs[@]}" 2>&1)"
        p_tests="${p_exp%% *}"
        [[ "$a_mt" == "listing $p_tests" && "$tl" == "$p_tests" && -n "$p_exp" && "$p_got" == "$p_exp" ]] && pass "live: '$shape' through the config: the runner lists $tl tests, the config sized the listing for $p_tests tests (applied-limit.json, mode listing); as a run the module's plan '$p_got' (tests, ms, mode) equals the independent computation" || fail "live: the config's resolution of '$shape' differs from the runner's or the independent computation" "runner lists '${tl:-none}', config applied '${a_mt:-none}', plan '${p_got:-none}', expected '${p_exp:-none}'"
      done
      # the runner has NO `-p` (the resolver does not read it): it refuses the line and lists nothing, so there is no run to size
      pr_o="$(cd "$g" && PATH="$pw_path" timeout 60 playwright test --list -p wide 2>&1 | tail -n 2)"
      [[ "$pr_o" == *"unknown option '-p'"* ]] && pass "live: the runner refuses -p (unknown option): the time limit's resolver reads only --project" || fail "live: the runner no longer refuses -p: the resolver must read it" "$(head -c 200 <<<"$pr_o")"
      # the runner's own option table against the scanner's (time-limit.ts: VALUE_OPTIONS, OPTIONAL_VALUE_OPTIONS, BOOLEAN_OPTIONS): an option the real `playwright test --help` lists that the sets lack, or lists with another arity,
      # is red here, so a runner upgrade that adds a value-taking option cannot reopen the bypass in which an option's value is read as `--list`
      hp_o="$(cd "$g" && PATH="$pw_path" timeout 30 playwright test --help 2>&1 | python3 -I -B "$union_script" --constants="$g/e2e/support/constants.ts" --help-drift "$g/e2e/support/time-limit.ts" 2>&1)"
      case "$hp_o" in
        "HELP OK"*) pass "live: the real 'playwright test --help' (runner $installed) lists no option the scanner's table lacks, with the arity it shows: ${hp_o#HELP OK: }";;
        *) fail "live: the runner's option table drifted from the scanner's (time-limit.ts)" "$hp_o";;
      esac
      kf="$(cat "${report_files[@]}" 2>/dev/null | grep -c "known-failure" || true)"
      [[ "${kf:-0}" -ge 1 || "$pinned_known_failures" -eq 0 ]] && pass "live: the known failures are annotated in the run's report ($pinned_known_failures pinned entries)" || fail "live: no known-failure annotation in the report although $pinned_known_failures entries are pinned"

      tar -C "$ws" -cf "$tmp/pristine.tar" packages/ui/src packages/ui/test/rows packages/tokens/src packages/theme/dist apps/gallery/e2e/support apps/gallery/playwright.config.ts
      restore() { rm -f "$ws"/packages/ui/test/rows/Zz.rows.tsx; tar -C "$ws" -xf "$tmp/pristine.tar"; }
      zzrows="$ws/packages/ui/test/rows/Zz.rows.tsx"
      wrows() { cat >"$zzrows" && echo "packages/ui/test/rows/Zz.rows.tsx" >>"$wlog"; }   # the one sanctioned whole-file write: the scratch rows file of the `Zz` component, from stdin
      zz_fine() { wrows <<'TSX'
export const rows = [
  { component: 'Zz', state: 'fine', render: () => <p>Fine</p> },
  { component: 'Zz', state: 'also fine', render: () => <p>Also fine</p> },
];
TSX
      }
      m_focus() { patch1 "$ws/$F_SW_CSS" "$A_SW_FOCUS" $'.ds-switch__control:focus-visible + .ds-switch__track {\n  outline: none;'; }
      m_rtl() { patch1 "$ws/$F_SW_CSS" "$A_SW_INSET" $'inset-block-start: 0;\n  left: 0;'; }
      m_size() { patch1 "$ws/$F_TOKENS" "$A_TOKEN_SIZE" '"6": { "$value": "1rem" }' && theme_rebuild; }   # the theme rebuild is the one sanctioned write under packages/theme/dist (it logs what the build changed)
      m_overflow() { wrows <<'TSX'
export const rows = [
  { component: 'Zz', state: 'fine', render: () => <p>Fine</p> },
  { component: 'Zz', state: 'also fine', render: () => <p style={{ inlineSize: 700 }}>This row is wider than a narrow screen</p> },
];
TSX
      }
      m_scan() { wrows <<'TSX'
export const rows = [
  { component: 'Zz', state: 'fine', render: () => <p>Fine</p> },
  { component: 'Zz', state: 'also fine', render: () => <img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" /> },
];
TSX
      }
      m_track_border() { patch1 "$ws/$F_SW_CSS" "$A_SW_FORCED" $'@media (forced-colors: active) {\n  .ds-switch__track {\n    border: 0;\n  }\n\n  .ds-switch__thumb {'; }
      m_ring_oklch() { patch1 "$ws/$F_SW_CSS" "$A_SW_RING" $'outline: none;\n  box-shadow: 0 0 0 3px oklch(0.35 0.15 260);'; }
      m_ring_mix() { patch1 "$ws/$F_SW_CSS" "$A_SW_RING" $'outline: none;\n  box-shadow: 0 0 0 3px color-mix(in srgb, black 80%, white);'; }
      m_ring_pale() { patch1 "$ws/$F_SW_CSS" "$A_SW_RING" $'outline: none;\n  box-shadow: 0 0 0 3px oklch(0.99 0 0);'; }
      m_checkbox_box() { patch1 "$ws/$F_CB_CSS" "$A_CB_BOX" $'inline-size: 1rem;\n  block-size: 1rem;'; }
      m_input_label() { patch1 "$ws/$F_IN_CSS" "$A_IN_LABEL" $'.ds-input__label {\n  text-align: left;'; }
      m_refuse_form() { printf "import { inputOf } from '../support/form.ts';\nexport const rows = [{ component: 'Zz', state: 'fine', render: () => <p>{String(inputOf)}</p> }];\n" | wrows; }
      m_refuse_a11y() { printf "import { roleOf } from '../support/a11y.ts';\nexport const rows = [{ component: 'Zz', state: 'fine', render: () => <p>{String(roleOf)}</p> }];\n" | wrows; }
      m_refuse_ns() { printf "import * as r from '../support/rendered.ts';\nexport const rows = [{ component: 'Zz', state: 'fine', render: () => <p>{String(r.makeSpy)}</p> }];\n" | wrows; }
      m_refuse_js_ns() { printf "import * as r from '../support/rendered.js';\nexport const rows = [{ component: 'Zz', state: 'fine', render: () => <p>{String(r.makeSpy)}</p> }];\n" | wrows; }
      m_button_switch() { printf "export const rows = [{ component: 'Zz', state: 'fine', render: () => <div><button type=\"button\" role=\"switch\" aria-checked=\"true\" style={{ border: '2px solid currentColor', background: 'transparent' }}>Notifications</button><span>on</span></div> }];\n" | wrows; }
      m_ring_rgb123() { patch1 "$ws/$F_SW_CSS" "$A_SW_RING" $'outline: none;\n  box-shadow: 0 0 0 3px rgb(1, 2, 3);'; }
      # the keyboard plan and the text link's shape (probes.ts and the Link and RadioGroup stylesheets)
      m_radio_arrow() { patch1 "$ws/$F_RG_CSS" "$A_RG_RING" $'label:not(:first-of-type) > .ds-radio-group__control:focus-visible {\n  outline: none;\n}\n\n'"$A_RG_RING"; }   # the ring is gone from every radio but the first: only a radio reached by ArrowDown is wrong
      m_plan_inputs() { gpatch "$g/e2e/support/probes.ts" "const radio = e instanceof HTMLInputElement && e.type === 'radio';" "const radio = false;"; }   # a plan that counts every input as a stop
      # the inline exception of the target-size check (WCAG 2.2 SC 2.5.8, "Inline"): a component mutant (the standalone link's padding gone: a 18 px tall inline-block link must be RED) and the mutants of the RULE
      m_link_pad() { patch1 "$ws/$F_LINK_CSS" "$A_LINK_STANDALONE" $'padding-block: 0;\n  padding-inline: var(--ds-space-inline-xs);'; }
      P_PROBES="$g/e2e/support/probes.ts"
      m_any_anchor() { gpatch "$P_PROBES" "  if (f === undefined) return null;" $'  if (f === undefined) return null;\n  if (f.anchor) return null;'; }
      m_no_sentence() { gpatch "$P_PROBES" "  if (!f.sentence) return 'an inline link is exempt only inside a sentence; this one is alone in its block';" "  "; }
      m_own_text() { gpatch "$P_PROBES" "t.parentElement.closest(controls) === null && drawnText(t)" "drawnText(t)"; }
      m_hidden_text() { gpatch "$P_PROBES" "return r.width > 1 && r.height > 1;" "return true;"; }
      m_no_text_rule() { gpatch "$P_PROBES" "  if (!f.drawsText) return 'an inline link is exempt only when it draws text; this one has no text';" "  "; }
      m_no_floor() { gpatch "$P_PROBES" "export const INLINE_FLOOR = 12;" "export const INLINE_FLOOR = 0;"; }
      z_alone() { zz_second '<p><a href="#a">Alone</a></p>'; }
      z_hidden() { zz_second '<p><a href="#a">Alone</a><span style={{ position: "absolute", inlineSize: 1, blockSize: 1, overflow: "hidden", clip: "rect(0 0 0 0)" }}>words nobody sees</span></p>'; }
      z_icon() { zz_second '<p>Read <a href="#a" aria-label="Home" style={{ display: "inline" }}><svg aria-hidden="true" width="16" height="16" /></a> here</p>'; }
      z_collapsed() { zz_second '<p>Read <a href="#a" style={{ fontSize: 4 }}>x</a> here</p>'; }
      m_link_nounder() { patch1 "$ws/$F_LINK_CSS" "$A_LINK_RULE" $'@media (forced-colors: active) {\n  .ds-link:any-link {\n    text-decoration: none !important;\n  }\n}\n\n'"$A_LINK_RULE"; }
      m_link_clearunder() { patch1 "$ws/$F_LINK_CSS" "$A_LINK_RULE" $'@media (forced-colors: active) {\n  .ds-link:any-link {\n    text-decoration-color: transparent !important;\n  }\n}\n\n'"$A_LINK_RULE"; }
      m_link_zerounder() { patch1 "$ws/$F_LINK_CSS" "$A_LINK_RULE" $'@media (forced-colors: active) {\n  .ds-link:any-link {\n    text-decoration-thickness: 0 !important;\n  }\n}\n\n'"$A_LINK_RULE"; }
      m_track_clear() { patch1 "$ws/$F_SW_CSS" "$A_SW_FORCED" $'@media (forced-colors: active) {\n  .ds-switch__track {\n    border-color: hsl(0 0% 0% / 0);\n    forced-color-adjust: none;\n  }\n\n  .ds-switch__thumb {'; }
      m_leak() { patch1 "$ws/$F_SW_TSX" "$A_SW_IMPORT" $'import { cx } from \'../../internal/cx.ts\';\nimport { inputOf } from \'../../../test/support/form.ts\';\n(globalThis as { leak?: unknown }).leak = inputOf;'; }
      zz_second() { printf "export const rows = [{ component: 'Zz', state: 'fine', render: () => <p>Fine</p> }, { component: 'Zz', state: 'also fine', render: () => %s }];\n" "$1" | wrows; }
      m_tall_child() { zz_second '<div style={{ inlineSize: 100, blockSize: 20 }}><div style={{ blockSize: 90 }}>Tall</div></div>'; }
      m_clipped_child() { zz_second '<div style={{ inlineSize: 100, blockSize: 20, overflowY: "hidden" }}><div style={{ blockSize: 90 }}>Tall</div></div>'; }
      m_shadow_out() { zz_second '<div style={{ inlineSize: 120, blockSize: 30 }}><button type="button" style={{ inlineSize: 100, blockSize: 30, boxShadow: "0 0 0 20px black, 0 40px 0 black", outline: "10px solid red", outlineOffset: 10 }}>Hi</button></div>'; }
      m_small_unlisted() { zz_second '<button type="button" aria-label="Close" style={{ inlineSize: 10, blockSize: 10, padding: 0 }} />'; }
      m_icon_block() { patch1 "$ws/$F_BTN_CSS" "$A_ICON_BOX" $'.ds-button__icon {\n  display: inline-flex;\n  flex: none;\n  block-size: 1rem;'; }
      m_icon_button_shrunk() { patch1 "$ws/$F_BTN_CSS" "$A_ICON_SLOT" $'.ds-button__icon > :is(svg, img) {\n  flex: none;\n  inline-size: 0.5rem;\n  block-size: 0.5rem;' && patch1 "$ws/$F_IB_CSS" "$A_IB_MD" $'.ds-button.ds-icon-button--md {\n  min-inline-size: 1rem;\n  max-inline-size: 1rem;'; }
      m_kf_entry() { gpatch "$g/e2e/support/known-failures.ts" 'KNOWN_FAILURES: readonly KnownFailure[] = [];' "KNOWN_FAILURES: readonly KnownFailure[] = [{ check: 'focus', component: 'X', row: 'y', reason: 'a made-up entry', match: [/^a made-up pattern text/] }];"; }
      m_kf_pin() { gpatch "$g/e2e/support/known-failures.ts" 'export const KNOWN_FAILURES_PINNED = 0;' 'export const KNOWN_FAILURES_PINNED = 1;'; }
      stays_green() { # <name> <mutation function> <selection args...>: a mutation the tier must ACCEPT (the selection is green with it), after the same selection ran green without it
        local name="$1" mutation="$2" o rc; shift 2
        if ! apply_mutant : "$mutation"; then fail "live mutant: $name" "$apply_err"; restore; return; fi
        o="$(sel "$@")"; rc=$?
        if [[ $rc -eq 0 ]] && grep -Eq '^ *[0-9]+ passed' <<<"$o" && ! grep -Eq '[0-9]+ (failed|skipped|flaky)' <<<"$o"; then pass "live mutant: $name: stays GREEN as it must ($(grep -E '^ *[0-9]+ passed' <<<"$o" | tail -n 1 | sed 's/^ *//'))"
        else fail "live mutant: $name must stay green" "rc=$rc; $(grep -E ' passed| failed|no visible|contrast' <<<"$o" | head -n 2 | head -c 240)"; fi
        restore; restored_clean || fail "live mutant: $name: after restore the workspace differs from the baseline taken before the mutant"
      }
      loosened() { # <name> <setup> <mutation of the RULE> <reason regex> <selection args...>: the control (rule intact) is RED for the stated reason; with the rule loosened the same selection is GREEN, so the loosening is a loophole the control row catches
        local name="$1" setup="$2" mutation="$3" reason="$4" o rc; shift 4
        restore; $setup; o="$(sel "$@")"; rc=$?
        if [[ $rc -eq 0 ]] || ! grep -Eq "$reason" <<<"$o"; then fail "live rule mutant control: $name: the unmutated rule must be RED for the stated reason" "rc=$rc; $(grep -E ' passed| failed' <<<"$o" | head -n 2 | head -c 200)"; restore; return; fi
        local ctl_line; ctl_line="$(grep -Eom1 "$reason" <<<"$o" | cut -c1-90)"
        if ! apply_mutant "$setup" "$mutation"; then fail "live rule mutant: $name" "$apply_err"; restore; return; fi
        o="$(sel "$@")"; rc=$?
        if [[ $rc -eq 0 ]] && grep -Eq '^ *[0-9]+ passed' <<<"$o" && ! grep -Eq '[0-9]+ (failed|skipped|flaky)' <<<"$o"; then pass "live rule mutant: $name: control RED for the stated reason ($ctl_line); with the rule loosened the same selection is GREEN ($(grep -E '^ *[0-9]+ passed' <<<"$o" | tail -n 1 | sed 's/^ *//')): the loophole is caught only by this rule"
        else fail "live rule mutant: $name: the loosened rule still failed the row" "rc=$rc; $(grep -E ' passed| failed' <<<"$o" | head -n 2 | head -c 200)"; fi
        restore; restored_clean || fail "live rule mutant: $name: after restore the workspace differs from the baseline taken before the mutant"
      }
      declare -A ctl_done=()
      mutant() { # <name> <setup for the control (or :)> <mutation function> <reason regex> <selection args...>
        local name="$1" setup="$2" mutation="$3" reason="$4"; shift 4
        local key="$setup $*" o rc
        if [[ -z "${ctl_done[$key]:-}" ]]; then
          restore; $setup; o="$(sel "$@")"; rc=$?
          if [[ $rc -ne 0 ]]; then fail "live mutant control: $name: the unmutated selection is GREEN" "$(grep -E 'passed|failed|Error' <<<"$o" | head -n 3 | head -c 300)"; restore; return; fi
          ctl_done[$key]="$(grep -E '^ *[0-9]+ passed' <<<"$o" | tail -n 1 | sed 's/^ *//')"
        fi
        if ! apply_mutant "$setup" "$mutation"; then fail "live mutant: $name" "$apply_err"; restore; return; fi
        o="$(sel "$@")"; rc=$?
        if [[ -n "${want_red:-}" ]] && ! grep -Eq "^ *${want_red} failed" <<<"$o"; then fail "live mutant: $name" "expected exactly ${want_red} failed tests; $(grep -E ' passed| failed' <<<"$o" | head -n 2 | head -c 200)"; want_red=""; restore; return; fi
        want_red=""
        if [[ $rc -ne 0 ]] && grep -Eq "$reason" <<<"$o"; then pass "live mutant: $name: RED for the stated reason ($(grep -Eom1 "$reason" <<<"$o" | cut -c1-90)); control GREEN (${ctl_done[$key]})"
        else fail "live mutant: $name" "rc=$rc, reason /$reason/ not found; $(grep -E ' passed| failed' <<<"$o" | head -n 2 | head -c 200)"; fi
        restore; restored_clean || fail "live mutant: $name: after restore the workspace differs from the baseline taken before the mutant"
      }
      mutant "an entry added to the known-failure list without touching its pin: the tier refuses to start" : m_kf_entry "the known-failure list has 1 entries and the pin says 0: growing the list is a deliberate edit of both" rows.spec.ts --project=narrow -g 'IconButton: default'
      mutant "the known-failure pin raised with no entry: the tier refuses to start" : m_kf_pin "the known-failure list has 0 entries and the pin says 1: growing the list is a deliberate edit of both" rows.spec.ts --project=narrow -g 'IconButton: default'
      # the limit's arithmetic (e2e/support/time-limit.ts) is held by its unit tests (test/time-limit.test.ts): a mutant of it is RED there, in the stated test, after the unmutated run was GREEN
      TL="$g/e2e/support/time-limit.ts"; tl_old=""; tl_new=""
      tl_file="$TL"
      m_tl() { gpatch "$tl_file" "$tl_old" "$tl_new"; }
      tl_unit() { local o rc; o="$(cd "$ws" && NO_COLOR=1 timeout 120 pnpm --dir apps/gallery exec vitest run test/time-limit.test.ts 2>&1)"; rc=$?; tl_rc=$rc; tl_out="$(sed 's/\x1b\[[0-9;]*m//g' <<<"$o")"; }
      restore; tl_unit
      if [[ $tl_rc -eq 0 ]]; then
        tl_control="$(grep -E 'Tests +[0-9]+ passed' <<<"$tl_out" | head -n 1 | sed 's/^ *//')"
        tlmutant() { # <name> <old text> <new text> <name of the unit test that must fail> [file, default time-limit.ts]
          tl_old="$2"; tl_new="$3"; tl_file="${5:-$TL}"; restore
          if ! apply_mutant : m_tl; then fail "live mutant: $1" "$apply_err"; restore; return; fi
          tl_unit
          if [[ $tl_rc -ne 0 ]] && grep -Eq "FAIL .*$4" <<<"$tl_out"; then pass "live mutant: $1: RED in the unit test '$4' (control: $tl_control)"
          else fail "live mutant: $1" "rc=$tl_rc, test /$4/ not among the failures; $(grep -E 'FAIL|Tests ' <<<"$tl_out" | head -n 2 | head -c 200)"; fi
          restore; restored_clean || fail "live mutant: $1: after restore the workspace differs from the baseline taken before the mutant"
        }
        tlmutant "the ceiling check removed (a tier past it would start)" 'if (derivedMs > CEILING_MS) {' 'if (false) {' 'trips at the first count past the ceiling'
        tlmutant "the environment may raise the limit" 'Math.min(env, derivedMs)' 'env' 'lets the environment lower the limit, never raise it'
        tlmutant "the per-test term dropped (the limit no longer follows the size)" 'return Math.ceil(BASE_MS + (tests * PER_TEST_MS) / workers);' 'return Math.ceil(BASE_MS);' 'follows the size'
        tlmutant "an environment value of 0 is taken as a limit" 'const ms = Number.isFinite(env) && env > 0 ?' 'const ms = Number.isFinite(env) && env >= 0 ?' 'ignores an environment value that is not a positive number'
        tlmutant "a count nobody computed becomes a limit" 'if (!Number.isInteger(tests) || tests < 0) throw new Error(`the tier' 'if (false) throw new Error(`the tier' 'refuses a count nobody computed'
        tlmutant "the media spec's fixed test is forgotten in the table (the count)" '"fixed": ["reduced motion: every row that animates stops animating"]' '"fixed": []' 'is 8 per row and 3 for the whole tier' "$g/e2e/support/constants.ts"
        tlmutant "a table row with no spec file (a spec removed, its row left)" '  "focus.spec.ts": {' $'  "ghost.spec.ts": { "projects": "all", "perRow": [], "fixed": [] },\n  "focus.spec.ts": {' 'has a key for every spec file of e2e/' "$g/e2e/support/constants.ts"
        tlmutant "the refusal no longer says how to shard locally" 'Locally, the suite does it with GALLERY_TIER_SHARDED=1 (' 'Locally, the suite does it with an environment variable (' 'trips at the first count past the ceiling'
        tlmutant "--project is matched case-sensitively" "join('.*') + '\$', 'i')" "join('.*') + '\$')" 'matches the way the runner does'
        tlmutant "an unresolvable --project pattern selects what did resolve (not the whole tier)" 'resolved ? projects.filter((p) => picked.has(p)) : []' 'projects.filter((p) => picked.has(p))' 'falls back to the whole tier'
        tlmutant "--workers is not counted" 'if (w !== null && /^[1-9][0-9]*$/.test(w)) workers = Math.min(Number(w), WORKERS);' 'if (w !== null && /^[1-9][0-9]*$/.test(w)) workers = WORKERS;' 'counts fewer workers and repeats'
        tlmutant "--repeat-each is not counted" 'if (r !== undefined && r !== null && /^[1-9][0-9]*$/.test(r)) repeat = Number(r);' 'repeat = 1;' 'counts fewer workers and repeats'
        tlmutant "an interactive run keeps the derived limit" 'const interactive = !scan.unknown && scan.options.some((o) => INTERACTIVE.has(o.name));' 'const interactive = false;' 'gives an interactive run the ceiling'
        tlmutant "an unknown option no longer makes the line a plain run (a --list after it is a listing again)" 'const listOnly = !scan.unknown && !pre && scan.options' 'const listOnly = !pre && scan.options' 'an option the table does not know makes the line a plain run'
        tlmutant "an unknown option no longer keeps an interactive flag from the ceiling" 'const interactive = !scan.unknown && scan.options' 'const interactive = scan.options' 'an option the table does not know makes the line a plain run'
        tlmutant "the scanner no longer skips the value of an option (--output --list is a listing again)" '      i++;' '      i += 0;' 'a value that looks like --list is a value'
        tlmutant "a value-taking option dropped from the table (--output is unknown, then a boolean)" "'--only-changed', '--output', '--project'," "'--only-changed', '--project'," 'has every option of the help in exactly the set that matches its shape'
        tlmutant "a scaled run past the ceiling is no longer warned about" 'if (CEILING_MS < derivedMs) {' 'if (false) {' 'warns once, in plain words, when a scaled run derives more than the ceiling it gets'
        tlmutant "a listing past the ceiling is refused like a run (it is no longer answered as a listing)" 'if (sel.listOnly) {' 'if (false) {' 'is not refused past the ceiling, gets the listing mode'
        tlmutant "a listing derives (and so may refuse) a limit before it gets the ceiling" 'return { ms: CEILING_MS, derivedMs: derive(tests, sel.workers)' 'limitFor(tests, envMs); return { ms: CEILING_MS, derivedMs: derive(tests, sel.workers)' 'is not refused past the ceiling, gets the listing mode'
        tlmutant "--list is not read as a listing" "const listOnly = !scan.unknown && !pre && scan.options.some((o) => o.name === '--list');" 'const listOnly = false;' 'reads --list as a listing-only line'
        tlmutant "a UI option no longer pre-empts the listing (--ui --list is a listing again)" "const pre = scan.options.some((o) => o.name === '--ui' ||" "const pre = false && scan.options.some((o) => o.name === '--ui' ||" 'does NOT list when a UI option pre-empts it'
        tlmutant "an empty UI value pre-empts the listing (the non-empty guard removed: --ui-port= --list is no listing)" " && o.value !== ''));" "));" 'does NOT pre-empt the listing with an EMPTY --ui-port/--ui-host value'
        tlmutant "the alias map loses an alias of the help" "{ '-c': '--config', '-g': '--grep'," "{ '-c': '--config'," 'has the short->long alias map of the help'
        tlmutant "an option the help makes variadic is missing from the table" "VARIADIC_OPTIONS: ReadonlySet<string> = new Set(['--project']);" "VARIADIC_OPTIONS: ReadonlySet<string> = new Set([]);" 'has the variadic options of the help'
        tlmutant "a run past the ceiling is no longer refused (the planned default shape skips the limit check)" 'const l = limitFor(tests, envMs);' 'const l = { ms: derive(tests), derivedMs: derive(tests) };' 'still refuses the default shape of a tier that has outgrown one run'
        tlmutant "PWDEBUG=0 is taken as debug mode (the runner takes it as off)" "value !== '' && value !== '0' && value !== 'false';" "value !== '';" 'reads PWDEBUG the way the installed runner does'
      else fail "live: the unit tests of the time limit (control of its mutants)" "rc=$tl_rc $(grep -E 'FAIL|Tests ' <<<"$tl_out" | head -n 2 | head -c 240)"; fi
      m_ceiling() { gpatch "$TL" 'export const CEILING_MS = 720_000;' 'export const CEILING_MS = 300_000;'; }
      # with the ceiling lowered under today's derived limit the tier is "past the ceiling": a RUN of the whole tier (a filter that matches no test, so nothing would run) is REFUSED and told to shard, a LISTING of the whole tier is not (it prints its total)
      ceil_out() { (cd "$g" && PATH="$pw_path" timeout 60 playwright test "$@" 2>&1 | head -c 6000); }
      # a listing prints one line per test (~80 KB) and its total is the LAST line: keep the tail, never the head (a head cap cut the total off)
      ceil_list() { (cd "$g" && PATH="$pw_path" timeout 60 playwright test --list 2>&1 | tail -n 5 | head -c 6000); }
      restore; cl_ctl="$(ceil_out -g zz-no-test-has-this-title)"
      if grep -q "outgrown one run" <<<"$cl_ctl"; then fail "live mutant control: the ceiling lowered under today's derived limit: the unmutated whole-tier run is not refused" "$(head -c 200 <<<"$cl_ctl")"
      elif ! apply_mutant : m_ceiling; then fail "live mutant: the ceiling lowered under today's derived limit" "$apply_err"
      else
        cl_run="$(ceil_out -g zz-no-test-has-this-title)"; cl_list="$(ceil_list)"
        if grep -Eq "the browser test tier refused to start: the browser test tier has outgrown one run: [0-9]+ tests derive a limit of [0-9]+ s, past the ceiling of 300 s" <<<"$cl_run" && grep -q "Shard it" <<<"$cl_run"; then pass "live mutant: the ceiling lowered under today's derived limit: a whole-tier RUN is REFUSED and told to shard (control: not refused)"
        else fail "live mutant: the ceiling lowered under today's derived limit: the whole-tier run was not refused for the stated reason" "$(head -c 300 <<<"$cl_run")"; fi
        if grep -Eq '^Total: [0-9]+ tests' <<<"$cl_list" && ! grep -q "outgrown one run" <<<"$cl_list"; then pass "live: past the ceiling, a plain whole-tier --list is NOT refused and prints its total ($(grep -E '^Total: ' <<<"$cl_list" | tail -n 1))"
        else fail "live: past the ceiling, a plain whole-tier --list is refused or prints no total" "$(head -c 300 <<<"$cl_list")"; fi
        # `--output --list` is a RUN (the runner takes the next word as the value of --output): it must be refused like any other whole-tier run, not planned as a listing; `--grep-invert --list` the same
        for byp in "--output --list -g zz-no-test-has-this-title" "--grep-invert --list -g zz-no-test-has-this-title"; do
          read -ra byp_args <<<"$byp"; cl_byp="$(ceil_out "${byp_args[@]}")"
          if grep -Eq "the browser test tier refused to start: the browser test tier has outgrown one run: [0-9]+ tests derive a limit of [0-9]+ s, past the ceiling of 300 s" <<<"$cl_byp" && grep -q "Shard it" <<<"$cl_byp"; then pass "live: past the ceiling, 'playwright test $byp' (a run: the option takes --list as its value) is REFUSED and told to shard"
          else fail "live: past the ceiling, 'playwright test $byp' was not refused (an option's value was read as --list)" "$(head -c 300 <<<"$cl_byp")"; fi
        done
      fi
      restore; restored_clean || fail "live mutant: the lowered ceiling: after restore the workspace differs from the baseline taken before the mutant"
      # the config's OWN wiring of the command line into the limit (a helper that re-runs the module never goes through it): a mutant that stops the config from passing its arguments makes the limit
      # of a `--project=wide` line the whole tier's. A `--list` is a listing (its limit is the ceiling whatever the selection), so what the config's own applied-limit.json shows of the wiring is the SIZE it planned for; control first
      # (the unmutated config sizes the listing for the piece, mode listing)
      applied_wide() { rm -f "$g/.e2e-out/applied-limit.json"; (cd "$g" && PATH="$pw_path" timeout 60 playwright test --list --project=wide >/dev/null 2>&1); sed -n 's/^{"ms":[0-9]*,"derivedMs":[0-9]*,"tests":\([0-9]*\),.*"mode":"\([a-z]*\)".*/\1 \2/p' "$g/.e2e-out/applied-limit.json" 2>/dev/null; }   # "<tests> <mode>", whatever the mode: a config that drops the command line plans a RUN of the whole tier (mode derived), not a listing
      m_cfg_argv() { gpatch "$g/playwright.config.ts" 'SPEC_PROJECTS, process.argv.slice(2), process.env' 'SPEC_PROJECTS, [], process.env'; }
      restore; aw_ctl="$(applied_wide)"; read -r aw_want _ < <(cd "$g" && PATH="$pw_path" timeout 30 node "$limit_script" "$g" wide 2>/dev/null)
      if [[ -z "$aw_want" || "$aw_ctl" != "$aw_want listing" ]]; then fail "live mutant control: the config's applied-limit.json for a --project=wide listing is sized for the piece" "applied '${aw_ctl:-none}' (tests, mode), the piece has '${aw_want:-none}' tests, mode listing"
      elif ! apply_mutant : m_cfg_argv; then fail "live mutant: the config stops passing its command line to the limit" "$apply_err"
      else
        aw_mut="$(applied_wide)"
        if [[ -n "$aw_mut" && "$aw_mut" != "$aw_ctl" ]]; then pass "live mutant: the config stops passing its command line to the limit: RED, the listing of a --project=wide line is planned as '$aw_mut' (tests, mode) instead of '$aw_ctl' (control GREEN)"
        else fail "live mutant: the config stops passing its command line to the limit was not told apart" "applied '${aw_mut:-none}' against '$aw_ctl'"; fi
      fi
      restore; restored_clean || fail "live mutant: the config's wiring: after restore the workspace differs from the baseline taken before the mutant"
      mutant "an icon that sticks out vertically (the package icon slot is shorter than the svg it holds): containment" : m_icon_block "containment: svg lies outside [^ ]*ds-button__icon[^ ]* on the block axis" rows.spec.ts --project=narrow -g 'IconButton: default'
      mutant "an icon button shrunk to 16 px wide (target size)" : m_icon_button_shrunk "the click target \(button\[type=button\]\) is 16\.00 x [0-9.]+ CSS px, below 24 x 24" rows.spec.ts --project=narrow -g 'IconButton: default'
      mutant "a child taller than the box that holds it, in a component the tier has never heard of (containment)" zz_fine m_tall_child "containment: div lies outside div on the block axis: [0-9.]+\.\.[0-9.]+ against" rows.spec.ts --project=narrow -g 'Zz: '
      mutant "a 10 x 10 native button in a component the tier has never heard of (target size from what renders, not from a list of names)" zz_fine m_small_unlisted "the click target \(button\[type=button\]\) is 10\.00 x 10\.00 CSS px, below 24 x 24" rows.spec.ts --project=narrow -g 'Zz: '
      stays_green "a child taller than its holder where the holder clips the block axis is not painted outside: not judged" m_clipped_child rows.spec.ts --project=narrow -g 'Zz: '
      stays_green "a focus ring, an outline and shadows that lie far outside a control are not part of its border box" m_shadow_out rows.spec.ts --project=narrow -g 'Zz: '
      mutant "the focus indicator removed from the Switch stylesheet" : m_focus 'no visible focus indicator appears' focus.spec.ts --project=narrow -g 'Switch: '
      mutant "a logical inset replaced by a physical one in the Switch stylesheet (right-to-left)" : m_rtl "does not lie over its track" rtl.spec.ts --project=narrow -g 'Switch: off'
      mutant "the control size token shrunk (target size)" : m_size "the click target \(label\) is 16\.00 x 32\.00" rows.spec.ts --project=narrow -g 'Checkbox: no-visible-label'
      mutant "a row made to overflow at the narrow width" zz_fine m_overflow "overflow: [0-9]+ finding" rows.spec.ts --project=narrow -g 'Zz: '
      mutant "an accessibility violation injected into one row" zz_fine m_scan "image-alt" rows.spec.ts --project=narrow -g 'Zz: '
      # a known failure excuses only what it names: a second, different problem in the row that has an entry (a second, narrower native button next to the excused one) fails the row
      mutant "the switch track's border removed in forced colours (the thumb's border no longer stands in for it)" : m_track_border "the element that draws the control's shape has no visible" media.spec.ts --project=narrow -g 'Switch: off.* forced colours'
      stays_green "a focus ring written as a box shadow in oklch()" m_ring_oklch focus.spec.ts --project=narrow -g 'Switch: '
      stays_green "a focus ring written as a box shadow in color-mix()" m_ring_mix focus.spec.ts --project=narrow -g 'Switch: '
      mutant "a near-white oklch() ring is read (red for its contrast), not dropped as no indicator" : m_ring_pale "focus indicator contrast 1\.0[0-9]:1 < 3:1" focus.spec.ts --project=narrow -g 'Switch: '
      mutant "the native box of a checkbox with no visible label shrunk in its stylesheet (target size)" : m_checkbox_box "the click target \(label\) is 16\.00 x 32\.00" rows.spec.ts --project=narrow -g 'Checkbox: no-visible-label'
      mutant "a field's label pinned to the physical left (right-to-left)" : m_input_label "the field's label centre is -[0-9.]+ px from the field centre" rtl.spec.ts --project=narrow -g 'Input: with-a-hint'
      mutant "a rows file imports test/support/form.ts" zz_fine m_refuse_form "Zz\.rows\.tsx imports '\.\./support/form\.ts'" rows.spec.ts --project=narrow -g 'Zz: '
      mutant "a rows file imports test/support/a11y.ts" zz_fine m_refuse_a11y "Zz\.rows\.tsx imports '\.\./support/a11y\.ts'" rows.spec.ts --project=narrow -g 'Zz: '
      mutant "a rows file takes a namespace import of the rendered helper" zz_fine m_refuse_ns "Zz\.rows\.tsx takes a namespace import" rows.spec.ts --project=narrow -g 'Zz: '
      mutant "a source file of the package leaks a test-tree helper into the bundle" : m_leak "the bundle contains 1 module" rows.spec.ts --project=narrow -g 'Switch: off.*\(ltr\)'
      mutant "a rows file takes a namespace import of the rendered helper, spelled with .js" zz_fine m_refuse_js_ns "Zz\\.rows\\.tsx takes a namespace import \\(\\*\\) from '\\.\\./support/rendered\\.js'" rows.spec.ts --project=narrow -g 'Zz: '
      mutant "the switch track's border colour set to a fully transparent hsl() in forced colours (clear by normalised alpha)" : m_track_clear "the element that draws the control's shape has no visible" media.spec.ts --project=narrow -g 'Switch: off.* forced colours'
      mutant "the focus ring removed from every radio but the first (the group is one Tab stop: the radios after the first are reached by the arrow key and judged)" : m_radio_arrow "radio [0-9]+ of [0-9]+ reached by ArrowDown: input\[type=radio\]: no visible focus indicator appears" focus.spec.ts --project=narrow -g 'RadioGroup: unselected'
      mutant "a focus plan that counts every input as a Tab stop (the second Tab leaves the page)" : m_plan_inputs "keyboard focus did not land on any element" focus.spec.ts --project=narrow -g 'RadioGroup: one-selected'
      mutant "the underline removed from the inline link in forced colours (a text link has no box: its underline is its shape)" : m_link_nounder "a text link needs a visible underline, or a border or outline, in forced-colours mode \(text-decoration-line none" media.spec.ts --project=narrow -g 'Link: inline-in-a-paragraph.* forced colours'
      mutant "the underline of the inline link made fully transparent in forced colours" : m_link_clearunder "a text link needs a visible underline, or a border or outline, in forced-colours mode \(text-decoration-line underline, transparent colour" media.spec.ts --project=narrow -g 'Link: inline-in-a-paragraph.* forced colours'
      mutant "the underline of the inline link given a thickness of 0 in forced colours" : m_link_zerounder "a text link needs a visible underline, or a border or outline, in forced-colours mode \(text-decoration-line underline, opaque colour, thickness 0px" media.spec.ts --project=narrow -g 'Link: inline-in-a-paragraph.* forced colours'
      mutant "the standalone link's padding removed (a link sized by itself, 18 px tall: the inline exception does not cover an inline-block link)" : m_link_pad "the click target \(a\) is [0-9.]+ x [0-9.]+ CSS px, below 24 x 24: an inline link is exempt only when its display is inline; this one is inline-block" rows.spec.ts --project=narrow -g 'Link: standalone-no-underline'
      loosened "any anchor exempt (the padded-off standalone link would pass)" m_link_pad m_any_anchor "this one is inline-block" rows.spec.ts --project=narrow -g 'Link: standalone-no-underline'
      loosened "the sentence condition dropped (a link alone in its block would pass)" z_alone m_no_sentence "this one is alone in its block" rows.spec.ts --project=narrow -g 'Zz: '
      loosened "the link's own words counted as the sentence around it" z_alone m_own_text "this one is alone in its block" rows.spec.ts --project=narrow -g 'Zz: '
      loosened "visually hidden words counted as a sentence" z_hidden m_hidden_text "this one is alone in its block" rows.spec.ts --project=narrow -g 'Zz: '
      loosened "the drawn-text condition dropped (an icon-only link in a sentence would pass)" z_icon m_no_text_rule "this one has no text" rows.spec.ts --project=narrow -g 'Zz: '
      loosened "the floor dropped (a collapsed inline link would pass)" z_collapsed m_no_floor "below the 12 px floor: a collapsed link" rows.spec.ts --project=narrow -g 'Zz: '
      # the focus walk's base for a radio (a group that paints its SELECTED state from its own state: a class set on change) and the forced-colours text link whose words are not in its flow
      z_radio_first() { wrows <<'TSX'
import { useState } from 'react';
const CSS = `
.zc { display: flex; gap: 8px; margin: 8px; }
.zc label { display: block; padding: 8px 12px; border: 1px solid #888; border-radius: 6px; }
.zc input:focus-visible { outline: none; }
.zc .card--sel { box-shadow: 0 0 0 2px #0033aa; }
.zc.first label:first-of-type input:focus-visible { outline: 3px solid #0033aa; outline-offset: 2px; }
.zc.all input:focus-visible { outline: 3px solid #0033aa; outline-offset: 2px; }
`;
const Group = ({ mode }: { mode: 'first' | 'all' }) => {
  const [sel, setSel] = useState('a');
  return (
    <div className={`zc ${mode}`} role="radiogroup" aria-label="Plan">
      <style>{CSS}</style>
      {['a', 'b', 'c'].map((v) => (
        <label key={v} className={sel === v ? 'card card--sel' : 'card'}>
          <input type="radio" name="g" value={v} checked={sel === v} onChange={() => setSel(v)} />
          Option {v}
        </label>
      ))}
    </div>
  );
};
export const rows = [
  { component: 'Zz', state: 'ring on the first radio only', render: () => <Group mode="first" /> },
  { component: 'Zz', state: 'ring on every radio', render: () => <Group mode="all" /> },
];
TSX
      }
      z_link_boxed() { zz_second '<p>See <a href="#x"><span style={{ display: "inline-block" }}>boxed label</span></a> now</p>'; }
      z_link_plain() { zz_second '<p>See <a href="#x"><span>plain label</span></a> now</p>'; }
      z_link_away() { zz_second '<p><a href="#x" style={{ display: "inline-block", blockSize: 24 }}><span style={{ position: "relative", insetBlockStart: 120, whiteSpace: "nowrap" }}>Away label</span></a></p>'; }
      m_radio_base_page() { gpatch "$P_PROBES" "sel.el === active ? sel.map : w.__ringBase;" "false ? sel.map : w.__ringBase;"; }   # a radio compared with the page before any focus: its selected-state style reads as a ring
      m_no_flow() { gpatch "$P_PROBES" $'    if (ATOMIC_INLINE.has(s.display)) return `an ${s.display} ${s.tag}`;\n' ""; }
      m_no_meet() { gpatch "$P_PROBES" "if (![...range.getClientRects()].some((tr) => own.some((ar) => overlaps(tr, ar)))) continue;" ""; }
      loosened "the base of a radio taken from the page before any focus (a radio with no ring of its own passes on the style its selected state gains)" z_radio_first m_radio_base_page "radio 2 of 3 reached by ArrowDown: input\[type=radio\]: no visible focus indicator" focus.spec.ts --project=narrow -g 'Zz: ring-on-the-first-radio-only'
      restore; z_radio_first; o="$(sel focus.spec.ts --project=narrow -g 'Zz: ring-on-every-radio')"; rc=$?
      if [[ $rc -eq 0 ]] && grep -Eq '^ *1 passed' <<<"$o"; then pass "live: a radio group that paints its selected state from its own state AND has a real :focus-visible ring on every radio is GREEN (the control of the radio base proof)"; else fail "live: the radio control row (ring on every radio)" "rc=$rc; $(grep -E ' passed| failed|Error' <<<"$o" | head -n 2 | head -c 200)"; fi
      restore
      loosened "the flow condition of the underline dropped (a link whose words sit in an inline-block span would pass)" z_link_boxed m_no_flow "inside an inline-block span: an underline on the anchor does not reach it" media.spec.ts --project=narrow -g 'Zz: '
      loosened "the text-meets-the-link condition dropped (a label placed away from the link would count as drawn text)" z_link_away m_no_meet "has no visible non-transparent border or outline" media.spec.ts --project=narrow -g 'Zz: '
      restore; z_link_plain; o="$(sel media.spec.ts --project=narrow -g 'Zz: ')"; rc=$?
      if [[ $rc -eq 0 ]] && grep -Eq '^ *2 passed' <<<"$o"; then pass "live: a link whose words sit in a plain inline span is GREEN in forced colours (the control of the flow proof)"; else fail "live: the plain inline span link row" "rc=$rc; $(grep -E ' passed| failed|Error' <<<"$o" | head -n 2 | head -c 200)"; fi
      restore
      stays_green "a button with the switch role and its own border, followed by a text span, is its own shape in forced colours" m_button_switch media.spec.ts --project=narrow -g 'Zz: '
      stays_green "a focus ring in rgb(1, 2, 3), a colour a sentinel would collide with" m_ring_rgb123 focus.spec.ts --project=narrow -g 'Switch: '
      # the harness's own mutants: the write check must REFUSE each of these (a refused mutant never reaches its test, so no browser runs); the controls (declared
      # changes through patch1, gpatch and the rows-file helper) must pass the same check
      h_raw() { sed -E -i 's/ds-input__label/ds-input__lbl/' "$ws/$F_IN_CSS"; }
      cpatch() { python3 -I -B -c 'import sys; p = sys.argv[1]; s = open(p).read(); open(p, "w").write(s.replace(sys.argv[2], sys.argv[3], 1))' "$@"; }
      h_helper() { cpatch "$ws/$F_SW_CSS" 'inset-block-start: 0;' 'inset-block-start: 1px;'; }
      h_undeclared() { patch1 "$ws/$F_IN_CSS" '.ds-input__required {' $'.ds-input__required {\n  color: red;'; }
      wproof() { # <name> <setup> <mutation> <refusal regex>
        local rc=0; apply_mutant "$2" "$3" || rc=$?
        if [[ $rc -ne 0 ]] && grep -Eq "$4" <<<"$apply_err"; then pass "live write check: $1: REFUSED ($(head -c 150 <<<"$apply_err" | tr '\n' ' '))"
        else fail "live write check: $1 was not refused as stated" "rc=$rc; $(head -c 200 <<<"$apply_err" | tr '\n' ' ')"; fi
      }
      wcontrol() { # <name> <setup> <mutation>
        if apply_mutant "$2" "$3"; then pass "live write check control: $1 is accepted"; else fail "live write check control: $1 was refused" "$apply_err"; fi
      }
      wcontrol "a declared patch1 change (outside the gallery, its own anchor)" : m_input_label
      wcontrol "a gpatch change inside the gallery" : m_kf_pin
      wcontrol "the scratch rows file through its helper, after a setup that also writes it" zz_fine m_overflow
      wproof "a change made with a raw sed -E -i" : h_raw "changed packages/ui/src/components/Input/Input.css outside the patch helpers: every change goes through patch1/gpatch so its anchor is declared and checked"
      wproof "a change through a helper defined elsewhere" : h_helper "changed packages/ui/src/components/Switch/Switch.css outside the patch helpers: every change goes through patch1/gpatch so its anchor is declared and checked"
      wproof "patch1 on an outside file with an undeclared literal anchor" : h_undeclared "patch1 refused: \(packages/ui/src/components/Input/Input.css, .*not a declared pair of the EXTERNAL ANCHORS block"
      # the theme's dist is an INPUT of the tier: a raw write there is refused, the sanctioned rebuild (m_size's) is accepted, a snapshot that cannot be taken refuses
      h_rawdist() { printf '.x{}\n' >>"$ws/packages/theme/dist/theme.css"; }
      wcontrol "the sanctioned theme rebuild after its declared patch (m_size)" : m_size
      wproof "a raw write under packages/theme/dist" : h_rawdist "changed packages/theme/dist/theme.css outside the patch helpers: every change goes through patch1/gpatch so its anchor is declared and checked"
      sv_snap="$snap_script"
      for kind in "raise SystemExit('boom')" "pass"; do
        snap_script="$tmp/crash.py"; echo "$kind" >"$snap_script"
        wproof "a snapshot script that does \`$kind\`" : : "^the write check could not take its snapshot$"
      done
      snap_script="$sv_snap"
      # a rows file added to the package appears in the gallery with no edit here: the control above ran its two rows
      zkey="zz_fine rows.spec.ts --project=narrow -g Zz: "
      [[ "${ctl_done[$zkey]:-}" == "2 passed"* ]] && pass "live: a rows file added to the package (two rows) was discovered and rendered with no edit in the gallery (${ctl_done[$zkey]})" || fail "live: the added rows file was not discovered" "${ctl_done[$zkey]:-none}"
      restore
      if diff -rq "$ws/packages/ui/src" "$ds_mod/packages/ui/src" >/dev/null && diff -rq "$ws/packages/tokens/src" "$ds_mod/packages/tokens/src" >/dev/null && diff -rq "$ws/packages/ui/test/rows" "$ui_rows" >/dev/null && diff -rq "$ws/apps/gallery/e2e/support" "$gal/e2e/support" >/dev/null; then pass "live: after the mutants the scratch packages and the gallery's support files equal the repository's (nothing leaked)"; else fail "live: a mutant left a change in the scratch packages"; fi
      pass "live section wall: $((SECONDS - live_start))s"
    fi
  fi
fi

end_region; fi

# conservation: this part ran exactly the cases it pins (a dropped or double-owned case moves the count; a skip replaces a pass, never adds one)
if [[ "$PART" != e || -z "${GALLERY_LIVE:-}" ]]; then
  pin_want="$(table_get "$PART_CASES" "$PART")"
  ran_cases=$((ok + bad - extra_bad + skipped))
  [[ "$ran_cases" == "$pin_want" ]] || { bad=$((bad + 1)); echo "FAIL part $PART ran $ran_cases cases, its pin is $pin_want"; }
fi
# identity, checked in EVERY part with code independent of the derivation above: the letter the invoked file name spells, read by sed (FAIL-only, adds no case)
exp_part="$(printf '%s' "${0##*/}" | sed -n -e 's/^ds-gallery-\([bcde]\)-selftest\.sh$/\1/p' -e 's/^ds-gallery-selftest\.sh$/a/p')"
[[ -n "$exp_part" && "$exp_part" == "$PART" ]] || { bad=$((bad + 1)); echo "FAIL part identity: the invoked file '${0##*/}' spells part '${exp_part:-none}', this run is part '$PART'"; }
echo "$ok ok, $bad failed${skipped:+, $skipped skipped} (part=$PART)"
if [[ $bad -eq 0 ]]; then exit 0; else exit 1; fi
