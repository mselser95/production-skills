#!/usr/bin/env bash
# verify-standard-startup-selftest.sh -- the two startup costs of verify-standard.sh
# stay fixed, and their output stays what it was.
#
#   L  PROBE_LOCK_TRIES=1 with the lock held returns AT ONCE (exit 2, the refusal
#      message). It used to sleep 5 s after its only try.
#   R  the evidence record (what every --merge and every full run writes) starts
#      ONE python3 for all rows, not two per row, and its "probes" array is byte
#      for byte what the per-row loop printed (pipes, quotes, backslashes, unicode,
#      a newline in the evidence, no rows).
#   M  each of the two is proven by mutation: the old behaviour put back into a
#      copy of the probe turns the case RED (the mutation is asserted applied).
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
probe="${PROBE:-$here/verify-standard.sh}"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
export TMPDIR="$work/tmp"; mkdir -p "$TMPDIR"
cases=0; failures=0
ok()  { cases=$((cases+1)); echo "  ok   $1"; }
bad() { failures=$((failures+1)); echo "  FAIL $1" >&2; }

# --- L: the lock ---------------------------------------------------------------
lock_case() { # lock_case <probe> [tries] -> prints "<rc> <millis> <refused:0|1>"
  local p="$1" tries="${2:-1}" fx="$work/lfx" lock out rc t0 t1
  rm -rf "$fx"; mkdir -p "$fx"
  ( cd "$fx" && printf 'module example.com/lk\n\ngo 1.22\n' > go.mod && printf 'tier: 2\n' > production.yaml \
    && git init -q && git add -A && git -c user.email=t@t -c user.name=t commit -qm i ) || { echo "fixture"; return; }
  lock="$TMPDIR/prod-probe-$(cd "$fx" && pwd -P | shasum | cut -c1-12).lock"
  mkdir "$lock"
  t0=${EPOCHREALTIME/./}
  out="$(cd "$fx" && PROBE_LOCK_TRIES="$tries" bash "$p" --group static --out "$work/o.json" 2>&1)"; rc=$?
  t1=${EPOCHREALTIME/./}
  rmdir "$lock" 2>/dev/null
  echo "$rc $(( (t1 - t0) / 1000 )) $(grep -cF 'refusing to run beside it' <<<"$out")"
}
read -r rc ms refused <<<"$(lock_case "$probe")"
if [[ "$rc" == 2 && "$refused" == 1 && "$ms" -lt 1500 ]]; then ok "L PROBE_LOCK_TRIES=1 on a held lock -> exit 2 + refusal in ${ms} ms (< 1500)"; else bad "L rc=$rc refused=$refused ms=$ms (wanted 2 / 1 / < 1500)"; fi

# --- R: the evidence record ----------------------------------------------------
# The OLD per-row loop, kept here as the reference for what the array must print.
reference() {
  local first=1 r d v e
  for r in "${ROWS[@]}"; do IFS='|' read -r d v e <<<"$r"
    [[ $first -eq 1 ]] || printf ',\n'; first=0
    printf '    { "dimension": %s, "verdict": "%s", "evidence": %s }' \
      "$(printf '%s' "$d" | python3 -c 'import json,sys;print(json.dumps(sys.stdin.read()))')" "$v" \
      "$(printf '%s' "$e" | python3 -c 'import json,sys;print(json.dumps(sys.stdin.read()))')"
  done
  printf '\n  ]\n}\n'
}
real_py=$(command -v python3)
mkdir -p "$work/shim"
cat > "$work/shim/python3" <<SH
#!/usr/bin/env bash
echo x >> "\$PY_LOG"
exec "$real_py" "\$@"
SH
chmod +x "$work/shim/python3"

record_case() { # record_case <probe> <kind> [crash] -> prints "<identical:0|1> <python3 calls>" (crash: "<rc> <records>")
  local p="$1" kind="$2" crash="${3:-}" fn="$work/fn.sh" rfx="$work/rfx" body ref
  awk '/^shard_write_record\(\) \{/ { on = 1 } on { print } on && /^}$/ { exit }' "$p" > "$fn"
  [[ -s "$fn" ]] || { echo "0 -1"; return; }
  rm -rf "$rfx"; mkdir -p "$rfx"
  ( cd "$rfx" && git init -q && printf 'x\n' > f && git add -A && git -c user.email=t@t -c user.name=t commit -qm i ) >/dev/null 2>&1
  ROWS=()
  if [[ "$kind" == many ]]; then
    ROWS=('plain|PASS|ok' 'pipes|PASS|a|b|c' 'quote"s|FAIL|say "hi" \ back\slash' $'uni|PASS|caf\xc3\xa9 \xe2\x80\x94 ok' $'nl|PASS|first line\nsecond line' 'empty-ev|NA|' 'nopipes' 'trail|PASS|ends with space ' 'a|b|c|' '|||' $'a|b|c|\n' 'x|y|z||' $'a|b|c||\nzz')
  fi
  export passes=1 fails=0 nas=0 SPEC=production.yaml   # read by the sourced function
  export PY_LOG="$work/py.log"; : > "$PY_LOG"
  # shellcheck disable=SC1090
  if [[ -n "$crash" ]]; then
    mkdir -p "$work/crash"; printf '#!/usr/bin/env bash\ncat >/dev/null\nexit 1\n' > "$work/crash/python3"; chmod +x "$work/crash/python3"
    # shellcheck disable=SC1090  # extracted from the probe at run time
    ( cd "$rfx" && source "$fn" && PATH="$work/crash:$PATH" shard_write_record >/dev/null 2>&1 ); local crc=$?
    echo "$crc $(ls "$rfx"/.prod/evidence/*.json 2>/dev/null | wc -l | tr -d ' ')"; return
  fi
    # shellcheck disable=SC1090  # extracted from the probe at run time
  ( cd "$rfx" && source "$fn" && PATH="$work/shim:$PATH" shard_write_record >/dev/null 2>&1 )
  local rec; rec=$(ls "$rfx"/.prod/evidence/*.json 2>/dev/null | head -1)
  [[ -n "$rec" ]] || { echo "0 -1"; return; }
  body=$(sed -n '/^  "probes": \[$/,$p' "$rec"; echo .); ref=$( { printf '  "probes": [\n'; reference; } ; echo .)
  local same=0; [[ "$body" == "$ref" ]] && same=1
  echo "$same $(wc -l < "$PY_LOG" | tr -d ' ')"
}
for kind in many none; do
  read -r same calls <<<"$(record_case "$probe" "$kind")"
  # the reference itself starts python3 per row but runs OUTSIDE the shim PATH, so the log counts only the probe's.
  if [[ "$same" == 1 && "$calls" -le 1 && "$calls" -ge 0 ]]; then ok "R $kind rows: record 'probes' array identical to the per-row loop, python3 started $calls time(s)"; else bad "R $kind rows: identical=$same python3 calls=$calls (wanted 1 / <= 1)"; fi
done

read -r crc nrec <<<"$(record_case "$probe" many crash)"
if [[ "$crc" != 0 && "$nrec" == 0 ]]; then ok "R a crashing python3 -> the record step exits non-zero ($crc) and writes no record"; else bad "R python3 crash: exit=$crc records=$nrec (wanted non-zero / 0)"; fi
read -r rc ms refused <<<"$(lock_case "$probe" abc)"
if [[ "$rc" == 2 && "$refused" == 1 ]]; then ok "L PROBE_LOCK_TRIES=abc -> exit 2 + the refusal message"; else bad "L non-numeric tries: rc=$rc refused=$refused (wanted 2 / 1)"; fi

# --- M: mutants (each asserted applied, each must turn its case RED) ------------
mutate() { # mutate <label> <python edit of s using old/new>
  python3 - "$probe" "$work/mut.sh" "$2" "$3" <<'PY' || { bad "M $1: the mutation did not apply"; return 1; }
import sys
s = open(sys.argv[1]).read()
old, new = sys.argv[3], sys.argv[4]
if s.count(old) != 1:
    sys.exit(1)
open(sys.argv[2], "w").write(s.replace(old, new))
PY
}
if mutate lock '  (( _i < _lock_tries )) && sleep 5' '  sleep 5'; then
  read -r rc ms refused <<<"$(lock_case "$work/mut.sh")"
  if [[ "$rc" == 2 && "$refused" == 1 && "$ms" -lt 1500 ]]; then bad "M unconditional sleep after the last try stayed GREEN (${ms} ms)"; else ok "M sleep after the last try -> L RED (${ms} ms)"; fi
fi
if mutate rows '  if (( ${#ROWS[@]} )); then' '  for _r in "${ROWS[@]}"; do python3 -c 0; done
  if (( ${#ROWS[@]} )); then'; then
  read -r same calls <<<"$(record_case "$work/mut.sh" many)"
  if [[ "$same" == 1 && "$calls" -le 1 ]]; then bad "M per-row python3 stayed GREEN ($calls calls)"; else ok "M per-row python3 -> R RED ($calls calls)"; fi
fi

if mutate crash-check "') || { echo \"verify-standard: evidence record: could not encode the rows as JSON (python3 failed); no record written\" >&2; exit 1; }" "')"; then
  read -r crc nrec <<<"$(record_case "$work/mut.sh" many crash)"
  if [[ "$crc" != 0 && "$nrec" == 0 ]]; then bad "M unchecked python3 exit stayed GREEN"; else ok "M unchecked python3 exit -> R RED (exit=$crc, records=$nrec)"; fi
fi
if mutate trailing-pipe '    if e.endswith("|") and "|" not in e[:-1]:
        e = e[:-1]
' ''; then
  read -r same calls <<<"$(record_case "$work/mut.sh" many)"
  if [[ "$same" == 1 ]]; then bad "M dropping bash read's trailing-| rule stayed GREEN"; else ok "M no trailing-| rule -> R RED (identical=$same)"; fi
fi
if mutate numeric-guard '[[ "$_lock_tries" =~ ^[0-9]+$ ]] && _lock_tries=$((10#$_lock_tries)) || _lock_tries=0' ':'; then
  read -r rc ms refused <<<"$(lock_case "$work/mut.sh" abc)"
  if [[ "$rc" == 2 && "$refused" == 1 ]]; then bad "M no numeric guard stayed GREEN"; else ok "M no numeric guard -> L RED (rc=$rc)"; fi
fi

if (( failures )); then echo "verify-standard-startup-selftest: FAIL -- $failures assertion(s)" >&2; exit 1; fi
echo "verify-standard-startup-selftest: PASS -- $cases ok"
