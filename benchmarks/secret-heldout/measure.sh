#!/usr/bin/env bash
# measure.sh [--reveal] [--seed N] [--n N] [--jobs N] SCANNER_CMD -- generate the held-out corpus into a tmp dir (gen.py), run SCANNER_CMD once per case
# with the case's FILES (absolute paths, sorted) appended as arguments; exit 1 = the case was flagged, exit 0 = clean, ANY OTHER exit is a scanner fault. Print recall and precision with Wilson 95% CIs per
# class family. AGGREGATE ONLY: which case missed is never printed. --reveal lists them and refuses unless HELDOUT_OWNER=1.
# The scanner's own output is discarded (stderr) or, if it writes to stdout, the run fails closed (exit 4) with a count only. Values are random per seed, generated at run time, removed on exit.
# PARALLEL: the cases are sharded round-robin over a bounded worker pool (--jobs N or HELDOUT_JOBS, default min(nproc, 4)); each worker scans its own
# cases with stdout captured to its own temp file and writes its own flagged/stat files; the aggregate is built from the sorted shards, so the report
# does not depend on scheduling order. ANY worker that dies or fails (no stat file, non-zero exit) fails the run closed (exit 5): no partial results.
# FAIL CLOSED, no escape hatch: any scanner exit not in {0,1} (error 2, timeout 124, SIGKILL 137, ...) -> exit 6, count of faulted cases only, NO report;
# each worker writes its processed-case count and the parent compares the sum with the generated cases: mismatch -> exit 7, no report.
# provenance: candidate (ttl 2027-06-30) -- pinning: false.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
reveal=(); seed=""; n=""; jobs="${HELDOUT_JOBS:-}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --reveal) reveal=(--reveal); shift ;;
    --seed) seed="$2"; shift 2 ;;
    --n) n="$2"; shift 2 ;;
    --jobs) jobs="$2"; shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
[[ $# -ge 1 ]] || { echo "usage: measure.sh [--reveal] [--seed N] [--n N] [--jobs N] SCANNER_CMD" >&2; exit 2; }
cmd="$*"
if [[ ${#reveal[@]} -gt 0 && "${HELDOUT_OWNER:-}" != "1" ]]; then
  echo "measure: --reveal refused: the corpus is sealed against rule writers (HELDOUT_OWNER=1 is the owner's switch)" >&2; exit 3
fi
T="$(mktemp -d "${TMPDIR:-/tmp}/heldout.XXXXXX")"; trap 'rm -rf "$T"' EXIT
args=(--out "$T"); [[ -n "$seed" ]] && args+=(--seed "$seed"); [[ -n "$n" ]] && args+=(--n "$n")
python3 -I -B "$here/gen.py" "${args[@]}" || exit 2
if [[ -z "$jobs" ]]; then
  jobs="$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 1)"; [[ "$jobs" =~ ^[0-9]+$ ]] || jobs=1; [[ "$jobs" -le 4 ]] || jobs=4
fi
[[ "$jobs" =~ ^[1-9][0-9]*$ ]] || { echo "measure: --jobs/HELDOUT_JOBS must be a positive integer" >&2; exit 2; }
cases=(); for d in "$T"/corpus/*/; do cases+=("$d"); done
[[ "$jobs" -le "${#cases[@]}" ]] || jobs="${#cases[@]}"
[[ "$jobs" -ge 1 ]] || { echo "measure: FAIL CLOSED: the generator produced no cases" >&2; exit 2; }
worker() { # worker W CASEDIR... : scans its cases serially; the stat file is written LAST, so a worker that died has none
  local w="$1" W d c r f files errs=0 noisy=0 done_n=0; shift; W="$T/w$w"; mkdir -p "$W" || return 1; : > "$W/flagged.txt" || return 1
  for d in "$@"; do
    c="$(basename "$d")"
    # run from outside the corpus; the case id is the only name the scanner is given
    files=(); while IFS= read -r f; do files+=("$f"); done < <(find "$d" -type f | sort)
    bash -c "$cmd \"\$@\"" scanner "${files[@]}" >"$W/scanner.out" 2>/dev/null; r=$?
    [[ ! -s "$W/scanner.out" ]] || noisy=$((noisy + 1))   # the scanner's stdout is never forwarded; a scanner that writes any fails the run closed
    # rc 0 clean, 1 flagged, anything else (2, timeout 124, SIGKILL 137, ...) is a scanner FAULT: counted, never attributed, never "flagged"
    if [[ "$r" -eq 1 ]]; then echo "$c" >> "$W/flagged.txt"; elif [[ "$r" -ne 0 ]]; then errs=$((errs + 1)); fi
    done_n=$((done_n + 1))
  done
  echo "$errs $noisy $done_n" > "$W/stat"
}
pids=(); for ((w = 0; w < jobs; w++)); do
  mine=(); for ((i = w; i < ${#cases[@]}; i += jobs)); do mine+=("${cases[$i]}"); done
  worker "$w" "${mine[@]}" & pids+=($!)
done
wfail=0; for p in "${pids[@]}"; do wait "$p" || wfail=$((wfail + 1)); done
errs=0; noisy=0; processed=0; : > "$T/flagged.txt"
for ((w = 0; w < jobs; w++)); do
  [[ -f "$T/w$w/stat" ]] || wfail=$((wfail + 1))
  read -r e nz dn < "$T/w$w/stat" 2>/dev/null || continue
  errs=$((errs + ${e:-0})); noisy=$((noisy + ${nz:-0})); processed=$((processed + ${dn:-0})); cat "$T/w$w/flagged.txt" >> "$T/flagged.txt"
done
[[ "$wfail" -eq 0 ]] || { echo "measure: FAIL CLOSED: $wfail worker(s) failed; nothing printed, no partial report" >&2; exit 5; }
sort -o "$T/flagged.txt" "$T/flagged.txt"
[[ "$noisy" -eq 0 ]] || { echo "measure: FAIL CLOSED: the scanner wrote to stdout in $noisy case(s); nothing printed, no report (a scanner must be silent)" >&2; exit 4; }
[[ "$processed" -eq "${#cases[@]}" ]] || { echo "measure: FAIL CLOSED: the workers processed $processed of ${#cases[@]} generated case(s); nothing printed, no report" >&2; exit 7; }
[[ "$errs" -eq 0 ]] || { echo "measure: FAIL CLOSED: $errs case(s) ended in a scanner fault (exit not 0 or 1: error, timeout, signal); nothing printed, no report" >&2; exit 6; }
python3 -I -B "$here/score.py" --labels "$T/labels.tsv" --flagged "$T/flagged.txt" "${reveal[@]}"
