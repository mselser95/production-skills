#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # dry is read, and here/ok/bad/skipped are set, by the file that sources this one
# monorepo-root-ci-common.sh -- sourced by monorepo-root-ci-selftest.sh (part a, and the file that holds every case and helper).
# The suite is split into parts, each its own file, each run alone (no shared state: every part makes its own $tmp):
#   monorepo-root-ci-selftest.sh (a), monorepo-root-ci-{b..h}-selftest.sh (each sources the file above, so $0 names the part).
# A part owns REGIONS (`region <id>` markers in the main file, one per section). Outside its regions a part runs DRY: pass, fail,
# skip, is, mut, mutn, pmut, amut and A (the assembler) return at once, so only the cheap helper definitions and scratch copies run.
# `--part all` (main file only) runs every region (the unsplit proof, and the count the table must equal).
# Conservation: MR_CI_TABLE lists part|cases|file|regions. Every part checks, at its end, that (1) its own case count (ok + failed +
# skipped) is its row's count, (2) every listed part file exists, (3) the rows sum to MR_CI_TOTAL, the pre-split count, and (4)
# every `region` id of the main file belongs to exactly one part. A case dropped, a part file deleted, or a region left out is RED.
MR_CI_TOTAL=350
# part|cases|file|regions   (TABLE-BEGIN)
MR_CI_TABLE=(
  "a|24|monorepo-root-ci-selftest.sh|s1 s2 s6"
  "b|32|monorepo-root-ci-b-selftest.sh|s3 s3b s3c s4"
  "c|33|monorepo-root-ci-c-selftest.sh|s3d s3d3 m3c"
  "d|95|monorepo-root-ci-d-selftest.sh|s3d2 par warn"
  "e|128|monorepo-root-ci-e-selftest.sh|s5 s6b"
  "f|15|monorepo-root-ci-f-selftest.sh|m3d"
  "g|12|monorepo-root-ci-g-selftest.sh|m3d2"
  "h|11|monorepo-root-ci-h-selftest.sh|m3d3"
)
# (TABLE-END)
MR_CI_MAIN="monorepo-root-ci-selftest.sh"
MR_CI_LIB="${BASH_SOURCE[0]}"
MR_CI_PART=a   # never read from the environment: the part is derived from the invoked file name (see mr_ci_init)
dry=0; MR_CI_OWN=" "
mr_ci_init() { # <invoked file ($0)> [--part all]: the part is the NAME of the file that was run, never the environment
  local inv derived row p n f r found=0; inv="$(basename -- "$1")"; shift
  unset FK_RC PARITY_TABLE   # env that would change a verdict (stub exit code, parity-table source): the suite sets FK_RC only inline per command
  if [[ "$inv" == "$MR_CI_MAIN" ]]; then derived=a
  elif [[ "$inv" =~ ^monorepo-root-ci-([b-z])-selftest\.sh$ ]]; then derived="${BASH_REMATCH[1]}"
  else echo "FAIL: run as monorepo-root-ci-selftest.sh or monorepo-root-ci-<b..h>-selftest.sh, not as $inv" >&2; exit 2; fi
  MR_CI_PART="$derived"
  case "$#" in
    0) ;;
    2) [[ "$1" == --part ]] || { echo "FAIL: the only argument is --part all" >&2; exit 2; }
       if [[ "$2" == all && "$derived" == a ]]; then MR_CI_PART=all
       elif [[ "$2" != "$derived" ]]; then echo "FAIL: --part $2 on the file of part $derived" >&2; exit 2; fi ;;
    *) echo "FAIL: the only argument is --part all" >&2; exit 2 ;;
  esac
  if [[ "$MR_CI_PART" == all ]]; then return 0; fi
  for row in "${MR_CI_TABLE[@]}"; do IFS='|' read -r p n f r <<<"$row"
    [[ "$p" == "$MR_CI_PART" ]] && { found=1; MR_CI_OWN=" $r "; }
  done
  ((found)) || { echo "FAIL: $inv is not a part in the table ($(for row in "${MR_CI_TABLE[@]}"; do printf '%s ' "${row%%|*}"; done))" >&2; exit 2; }
}
# region <id>: the cases from here to the next region belong to the part that lists <id>
region() {
  [[ -n "${MR_CI_TRACE:-}" ]] && echo "#region $1" >&2
  if [[ "$MR_CI_PART" == all || "$MR_CI_OWN" == *" $1 "* ]]; then dry=0; else dry=1; fi
}
mr_ci_conserve() {
  dry=0
  local n=$((ok + bad + skipped)) row p c f r sum=0 want="" msg="" ids dup
  for row in "${MR_CI_TABLE[@]}"; do IFS='|' read -r p c f r <<<"$row"
    sum=$((sum + c)); [[ "$p" == "$MR_CI_PART" ]] && want="$c"
    [[ -f "$here/scripts/tests/$f" ]] || msg+="part file $f is missing; "
    [[ "$f" == "$([[ "$p" == a ]] && echo "$MR_CI_MAIN" || echo "monorepo-root-ci-$p-selftest.sh")" ]] || msg+="part $p lists file $f, not the file its name derives; "
  done
  [[ "$MR_CI_PART" == all ]] && want="$MR_CI_TOTAL"
  # the environment never picks the part: MR_CI_PART=b / all exported, EVERY part's file still resolves to its own letter and regions
  local leak got
  for row in "${MR_CI_TABLE[@]}"; do IFS='|' read -r p c f r <<<"$row"
    for leak in b all; do
      got="$(env MR_CI_PART="$leak" bash -c '. "$1"; mr_ci_init "$2"; printf "%s|%s" "$MR_CI_PART" "$MR_CI_OWN"' _ "$MR_CI_LIB" "$f" 2>&1)"
      [[ "$got" == "$p| $r " ]] || msg+="MR_CI_PART=$leak in the environment changed part $p ($got); "
    done
  done
  [[ "$sum" == "$MR_CI_TOTAL" ]] || msg+="the table sums to $sum, the suite had $MR_CI_TOTAL; "
  [[ "$n" == "$want" ]] || msg+="part $MR_CI_PART ran $n cases, the table says $want; "
  ids="$(grep -o '^region [A-Za-z0-9]*' "$here/scripts/tests/$MR_CI_MAIN" | cut -d' ' -f2 | sort)"
  dup="$(for row in "${MR_CI_TABLE[@]}"; do IFS='|' read -r p c f r <<<"$row"; tr ' ' '\n' <<<"$r"; done | grep . | sort | diff - <(printf '%s\n' "$ids") 2>&1 | head -n 3 | tr '\n' ' ')"
  [[ -z "$dup" ]] || msg+="regions are not owned exactly once ($dup); "
  # identity, checked in EVERY part with code independent of mr_ci_init: the letter the invoked file name ($0) spells, read by sed (FAIL-only, adds no case)
  exp="$(printf '%s' "${0##*/}" | sed -n -e 's/^monorepo-root-ci-\([b-z]\)-selftest\.sh$/\1/p' -e 's/^monorepo-root-ci-selftest\.sh$/a/p')"
  [[ -n "$exp" && ( "$exp" == "$MR_CI_PART" || ( "$exp" == a && "$MR_CI_PART" == all ) ) ]] || msg+="part identity: the invoked file '${0##*/}' spells part '${exp:-none}', this run is part '$MR_CI_PART'; "
  if [[ -z "$msg" ]]; then echo "ok   conservation: part=$MR_CI_PART ran $n of $MR_CI_TOTAL cases, every part file present, every region owned once"
  else echo "FAIL conservation -- $msg"; bad=$((bad + 1)); fi
}
