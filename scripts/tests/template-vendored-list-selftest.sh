#!/usr/bin/env bash
# template-vendored-list-selftest.sh -- every prod-new/template/scripts/tests/*.sh AND every
# top-level prod-new/template/scripts/* file must be listed in stamp-template-provenance.sh's
# VENDORED array, or sit in EXCLUDED below with a reason (data, not code). A file missing from it
# is never stamped, so an edit to it drifts invisibly in every scaffolded repo (3 tests went
# missing that way; then a new top-level script left unlisted with its test listed, 40476c9c / fab84e08).
# provenance: candidate
# ttl: 2027-01-20
# TEMPLATE_SCRIPTS=<dir> points at another template scripts/ dir (used by the negative fixture).
# Usage: bash <this>   Exit: 0 all listed, 1 a case failed, 2 cannot run.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
real="${TEMPLATE_SCRIPTS:-$root/prod-new/template/scripts}"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/template-vendored-list-selftest.XXXXXX") || exit 2
trap 'rm -rf "$TMP"' EXIT

# Top-level scripts/ files deliberately NOT vendored. Each needs a reason; data only, never code.
EXCLUDED=(
  coverage-floors.txt   # per-repo DATA generated from the scaffold's first coverage run (see the stamper's comment)
)

# unlisted <template-scripts-dir> -> prints each tests/*.sh not in the VENDORED array; rc 2 if unparseable
unlisted() {
  local d="$1" list f n=0
  list=$(sed -n '/^VENDORED=(/,/^)/p' "$d/stamp-template-provenance.sh" | sed 's/#.*//' | awk 'NF && $1 != "VENDORED=(" && $1 != ")" {print $1}')
  [ -n "$list" ] || { echo "cannot parse VENDORED" >&2; return 2; }
  for f in "$d"/tests/*.sh; do
    [ -f "$f" ] || continue
    n=$((n+1))
    grep -qxF "scripts/tests/$(basename "$f")" <<<"$list" || echo "scripts/tests/$(basename "$f")"
  done
  for f in "$d"/*; do
    [ -f "$f" ] || continue
    b=$(basename "$f")
    case " ${EXCLUDED[*]} " in *" $b "*) continue;; esac
    grep -qxF "scripts/$b" <<<"$list" || echo "scripts/$b"
  done
  [ "$n" -gt 0 ] || { echo "no template tests found" >&2; return 2; }
  return 0
}

CASES=0; FAILED=0
check() { CASES=$((CASES+1)); if [ "$2" = "$3" ]; then printf '  ok   %-60s %s\n' "$1" "$3"
  else printf '  FAIL %-60s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED+1)); fi; }

# real template: nothing unlisted (and the parse worked)
out=$(unlisted "$real"); rc=$?
check "template: every tests/*.sh is in VENDORED (parse rc)" 0 "$rc"
check "template: no unlisted test file" "" "$out"

# negative fixture: copy the template, add a test file nobody lists -> it must be reported
mkdir -p "$TMP/t/tests"
cp "$real/stamp-template-provenance.sh" "$TMP/t/"
cp "$real"/tests/*.sh "$TMP/t/tests/"
echo '#!/bin/sh' > "$TMP/t/tests/zz-new-selftest.sh"
check "NEG: a new unlisted tests/*.sh is reported" "scripts/tests/zz-new-selftest.sh" "$(unlisted "$TMP/t")"

# negative fixture 2: drop a listed entry -> that file is reported
sed '/^  scripts\/tests\/retry-selftest.sh$/d' "$real/stamp-template-provenance.sh" > "$TMP/t/stamp-template-provenance.sh"
rm "$TMP/t/tests/zz-new-selftest.sh"
check "NEG: a de-listed entry is reported" "scripts/tests/retry-selftest.sh" "$(unlisted "$TMP/t")"

# negative fixture 2b (the 40476c9c / fab84e08 shape): a new top-level script unlisted, its test listed
cp "$real/stamp-template-provenance.sh" "$TMP/t/"
echo '#!/bin/sh' > "$TMP/t/zz-new-fitness.sh"
check "NEG: a new unlisted top-level script is reported" "scripts/zz-new-fitness.sh" "$(unlisted "$TMP/t")"
rm "$TMP/t/zz-new-fitness.sh"
echo data > "$TMP/t/coverage-floors.txt"
check "excluded data file is not reported" "" "$(unlisted "$TMP/t")"

# negative fixture 3: an unparseable stamper is rc 2, never a silent pass
echo 'nothing' > "$TMP/t/stamp-template-provenance.sh"
unlisted "$TMP/t" >/dev/null 2>&1; check "NEG: unparseable VENDORED -> rc 2, not a pass" 2 "$?"

# --- MUTATION PROOFS (p744): one planted change per COPY of stamp-template-provenance.sh, each copy inside its own fresh root
# ($TMP/m-<name>.XXXXXX). The anchor must hit exactly once, the mutant must differ from the original and PARSE; the real stamper must give
# EXACTLY <real-want> and the mutant EXACTLY <mut-want> ("rc|last line"). A crash or a neuter is never RED.
tprobe() { # root stamper kind -> "rc|last line"
  local md="$1" g="$2" k="$3" d o rc; d="$md/d-$(basename "$g" .sh)"; mkdir -p "$d/tests" "$d/unit/scripts"
  cp "$g" "$d/stamp-template-provenance.sh"
  case "$k" in
    unlisted)    printf '#!/bin/sh\n' > "$d/tests/retry-selftest.sh"; printf '#!/bin/sh\n' > "$d/verify-image.sh"; printf '#!/bin/sh\n' > "$d/tests/verify-image-selftest.sh"
                 o="$(unlisted "$d" 2>&1)"; rc=$? ;;
    stamp|stamp-empty)
                 printf 'x: 1\n' > "$d/unit/production.yaml"; [ "$k" = stamp ] && printf '#!/bin/sh\n' > "$d/unit/scripts/verify-standard.sh"
                 o="$(cd "$d" && PROD_UNIT_ROOT="$d/unit" TEMPLATE_DIR="$d/none" TEMPLATE_DIGEST_FILE="$d/none" HOME="$d" bash "$d/stamp-template-provenance.sh" 2>&1)"; rc=$? ;;
  esac
  printf '%s|%s' "$rc" "$(printf '%s\n' "$o" | tail -n 1)"
}
mutant() { # name anchor replacement kind real-want mut-want
  CASES=$((CASES+1))
  local md r m caught=0; md="$(mktemp -d "$TMP/m-$1.XXXXXX")" || { FAILED=$((FAILED+1)); return 1; }
  cp "$real/stamp-template-provenance.sh" "$md/real.sh"
  if ! OLD="$2" NEW="$3" SRC="$md/real.sh" OUT="$md/mut.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || [[ ! -s "$md/mut.sh" ]] || cmp -s "$md/real.sh" "$md/mut.sh"; then
    echo "  FAIL [mutation $1]: anchor not found exactly once, or the mutant is empty or identical to the original" >&2; FAILED=$((FAILED+1)); return 0
  fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$md/mut.sh" 2>/dev/null; then echo "  FAIL [mutation $1]: the mutant does not parse" >&2; FAILED=$((FAILED+1)); return 0; fi
  r="$(tprobe "$md" "$md/real.sh" "$4")"; m="$(tprobe "$md" "$md/mut.sh" "$4")"
  if [[ "$r" == "$5" && "$m" == "$6" ]]; then caught=1; fi
  if (( caught )); then echo "MUTATION-RED: $1"
  else echo "  FAIL [mutation $1 not RED]: real='$r' want '$5'; mutant='$m' want '$6'" >&2; FAILED=$((FAILED+1)); fi
}
# every mutant is also run as a CRASH (a syntax error planted after its replacement) and as a NEUTER (replacement == original); neither may print MUTATION-RED
mcase() { # same arguments as mutant
  local a=("$@") o
  mutant "$@"
  a[2]="${a[2]}"$'\n@@@ ( syntax error'
  o="$(mutant "${a[@]}" 2>&1)"; CASES=$((CASES+1))
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "  FAIL [mutation $1]: the CRASH proof was not refused: ${o:0:200}" >&2; FAILED=$((FAILED+1)); }
  a=("$@"); a[2]="${a[1]}"
  o="$(mutant "${a[@]}" 2>&1)"; CASES=$((CASES+1))
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "  FAIL [mutation $1]: the NEUTER proof was not refused: ${o:0:200}" >&2; FAILED=$((FAILED+1)); }
}
# 1. a top-level script dropped from VENDORED -> it is never stamped, and the list check reports it
mcase vendored-top-level-entry-dropped $'  scripts/verify-image.sh\n' '' unlisted \
  '0|' '0|scripts/verify-image.sh'
# 2. a test dropped from VENDORED -> same, for tests/*.sh
mcase vendored-test-entry-dropped $'  scripts/tests/retry-selftest.sh\n' '' unlisted \
  '0|' '0|scripts/tests/retry-selftest.sh'
# 3. the array opener renamed -> the list cannot be parsed (rc 2, never a silent pass)
mcase vendored-opener-renamed 'VENDORED=(' 'VENDORED_X=(' unlisted \
  '0|' '2|cannot parse VENDORED'
# 4. the loop over VENDORED no longer counts a stamped file -> a stamp over real files reports none
mcase loop-count-dropped 'n=$((n+1))' 'n=$((n+0))' stamp \
  '0|stamped 1 vendored file(s) into .prod/template-provenance.yaml (from production-skills@no-digest-beside-template)' \
  '2|stamp-template-provenance: no vendored files found -- refusing to write an empty stamp.'
# 5. the empty-stamp refusal disabled -> a stamp over zero files is written and reported as a stamp
mcase empty-stamp-guard-dropped '(( n == 0 ))' '(( n == 99 ))' stamp-empty \
  '2|stamp-template-provenance: no vendored files found -- refusing to write an empty stamp.' \
  '0|stamped 0 vendored file(s) into .prod/template-provenance.yaml (from production-skills@no-digest-beside-template)'

if (( FAILED > 0 )); then echo "template-vendored-list selftest: $FAILED of $CASES case(s) FAILED"; exit 1; fi
echo "template-vendored-list selftest: $CASES case(s) passed"
