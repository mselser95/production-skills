#!/usr/bin/env bash
# grype-db-pin-selftest.sh -- the pinned grype DB: scripts/grype-db-age.sh (WARN at 7 days, FAIL at 30, clock injected with --today
# so no case reads the real clock), scripts/grype-db-pin.sh (a wrong archive checksum is refused before any import; a right one is
# imported once and then a cache hit; a marker for another sha is no hit), and the live pin file parses. Hermetic: curl and grype
# are shims, no network. One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the 7/30 day limits and the shim-ed download are the hypothesis.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/grypedb.XXXXXX")"; trap 'rm -rf "$T"' EXIT
age="$root/scripts/grype-db-age.sh"; prep="$root/scripts/grype-db-pin.sh"
ok=0; bad=0
check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; ok=$((ok + 1)); else echo "FAIL $1 (want '$2', got '$3')"; bad=$((bad + 1)); fi; }
printf 'GRYPE_DB_URL=https://x.invalid/db.tar.zst\nGRYPE_DB_SHA256=%064d\nGRYPE_DB_BUILT=2030-01-01\n' 1 >"$T/age.pin"
a() { GRYPE_DB_PIN_FILE="$T/age.pin" bash "$age" --today "$1" 2>&1; echo "rc=$?"; }
for c in "2030-01-07 ok rc=0" "2030-01-08 WARN rc=0" "2030-01-30 WARN rc=0" "2030-01-31 FAIL rc=1" "2029-12-31 FAIL rc=1" "2031-06-01 FAIL rc=1"; do
  read -r d w r <<<"$c"; o="$(a "$d")"; check "age at $d: $w $r" "$w $r" "$(awk '{print $1}' <<<"$o" | head -1) $(tail -1 <<<"$o")"; done
check "age: a bad date is exit 2" "rc=2" "$(a 2030-13-45 | tail -1)"
check "age: GRYPE_DB_TODAY injects the clock" "FAIL" "$(GRYPE_DB_TODAY=2030-03-01 GRYPE_DB_PIN_FILE="$T/age.pin" bash "$age" 2>&1 | awk '{print $1}')"
# the live pin: well formed, and not already past its limit on its own build date + 29 days
livesha="$(bash "$prep" sha)"; [[ "$livesha" =~ ^[0-9a-f]{64}$ ]] && livesha=yes || livesha=no
check "live pin: sha is 64 hex" "yes" "$livesha"
built="$(sed -n 's/^GRYPE_DB_BUILT=//p' "$root/scripts/grype-db.pin")"
d29="$(python3 -I -c 'import sys,datetime as d; print(d.date.fromisoformat(sys.argv[1])+d.timedelta(days=29))' "$built")"
d31="$(python3 -I -c 'import sys,datetime as d; print(d.date.fromisoformat(sys.argv[1])+d.timedelta(days=31))' "$built")"
check "live pin: WARN not FAIL at built+29" "rc=0" "$(bash "$age" --today "$d29" >/dev/null 2>&1; echo "rc=$?")"
check "live pin: FAIL at built+31" "rc=1" "$(bash "$age" --today "$d31" >/dev/null 2>&1; echo "rc=$?")"
# prepare: shims
mkdir -p "$T/bin"; printf 'the archive' >"$T/archive"; sum="$(shasum -a 256 "$T/archive" | cut -d' ' -f1)"
cat >"$T/bin/curl" <<EOS
#!/bin/bash
echo x >>"$T/curl.calls"; o=""; while [[ \$# -gt 0 ]]; do [[ "\$1" == -o ]] && o="\$2"; shift; done; cp "$T/archive" "\$o"
EOS
cat >"$T/grype" <<EOS
#!/bin/bash
echo x >>"$T/grype.calls"; mkdir -p "\$GRYPE_DB_CACHE_DIR/6"; echo db >"\$GRYPE_DB_CACHE_DIR/6/vulnerability.db"
EOS
chmod +x "$T/bin/curl" "$T/grype"; : >"$T/vuln-scan.sh"
mkpin() { printf 'GRYPE_DB_URL=https://x.invalid/db.tar.zst\nGRYPE_DB_SHA256=%s\nGRYPE_DB_BUILT=2030-01-01\n' "$1" >"$T/p.pin"; }
p() { PATH="$T/bin:$PATH" GRYPE_DB_PIN_FILE="$T/p.pin" GRYPE_DB_PIN_GRYPE="$T/grype" bash "$prep" prepare "$T/db" "$T/vuln-scan.sh" 2>&1; echo "rc=$?"; }
calls() { [[ -e "$T/$1.calls" ]] || { echo 0; return; }; wc -l <"$T/$1.calls" | tr -d ' '; }
mkpin "$(printf '%064d' 2)"; o="$(p)"
check "prepare: a wrong checksum is refused" "rc=1" "$(tail -1 <<<"$o")"
check "prepare: ... naming the mismatch" "yes" "$(grep -q 'refusing to import it' <<<"$o" && echo yes || echo no)"
check "prepare: ... and nothing was imported" "0 no" "$(calls grype) $([[ -e "$T/db/pinned.sha256" ]] && echo yes || echo no)"
mkpin "$sum"; o="$(p)"
check "prepare: the right checksum imports" "rc=0 1" "$(tail -1 <<<"$o") $(calls grype)"
check "prepare: and records the pinned sha" "$sum" "$(cat "$T/db/pinned.sha256")"
o="$(p)"
check "prepare: a second run is a cache hit (no download, no import)" "rc=0 2 1" "$(tail -1 <<<"$o") $(calls curl) $(calls grype)"
echo "$(printf '%064d' 3)" >"$T/db/pinned.sha256"; o="$(p)"
check "prepare: a marker of another sha is no hit" "rc=0 2" "$(tail -1 <<<"$o") $(calls grype)"
# MUTATION CASES: one planted change per COPY of the gate; the key fixture must go RED (the real gate refuses it, the mutant accepts it).
# A mutation whose anchor is not found exactly once, or that leaves the copy identical, FAILS loudly (no MUTATION-RED line for it).
mutant() { # name src old new fixture-fn real-rc : fixture-fn "<script>" runs the gate; real must exit EXACTLY real-rc AND the mutated copy exit 0
  local m="$T/m-$1/mut.sh" real=0 mut=0 rc; mkdir -p "$T/m-$1"  # own dir: dirname of the mutant is never a shared temp dir
  if ! OLD="$3" NEW="$4" SRC="$2" OUT="$m" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$2" "$m"; then
    echo "FAIL [mutation $1]: anchor not found exactly once (or the mutant is identical to the original)"; bad=$((bad + 1)); return 0
  fi
  "$5" "$2" >/dev/null 2>&1; rc=$?; [[ $rc -eq $6 ]] && real=1
  "$5" "$m" >/dev/null 2>&1; rc=$?; [[ $rc -eq 0 ]] && mut=1  # exact rc: a crashed mutant is not RED
  if [[ $real -eq 1 && $mut -eq 1 ]]; then ok=$((ok + 1)); echo "MUTATION-RED: $1"; else echo "FAIL [mutation $1 not RED] (real refuses=$real, mutant accepts=$mut)"; bad=$((bad + 1)); fi
}
fx_age_old() { GRYPE_DB_PIN_FILE="$T/age.pin" bash "$1" --today 2031-06-01; }
fx_age_future() { GRYPE_DB_PIN_FILE="$T/age.pin" bash "$1" --today 2029-12-31; }
fx_wrong_sum() { mkpin "$(printf '%064d' 2)"; rm -rf "$T/mdb"; PATH="$T/bin:$PATH" GRYPE_DB_PIN_FILE="$T/p.pin" GRYPE_DB_PIN_GRYPE="$T/grype" bash "$1" prepare "$T/mdb" "$T/vuln-scan.sh"; }
fx_bad_sha_pin() { printf 'GRYPE_DB_URL=https://x.invalid/db.tar.zst\nGRYPE_DB_SHA256=nothex\nGRYPE_DB_BUILT=2030-01-01\n' >"$T/bad.pin"; GRYPE_DB_PIN_FILE="$T/bad.pin" bash "$1" sha; }
# 1. the 30-day FAIL limit dropped -> a pin a year old is only a warning
mutant age-limit-dropped "$age" 'if [[ "$age" -lt 0 || "$age" -ge 30 ]]; then' 'if [[ "$age" -lt 0 ]]; then' fx_age_old 1
# 2. the negative-age refusal dropped -> a pin built in the future (a clock or typo error) is called fresh
mutant future-built-accepted "$age" 'if [[ "$age" -lt 0 || "$age" -ge 30 ]]; then' 'if [[ "$age" -ge 30 ]]; then' fx_age_future 1
# 3. the archive checksum comparison dropped -> a tampered DB archive is imported
mutant checksum-compare-dropped "$prep" '[[ "$have" == "$want" ]] ||' 'true ||' fx_wrong_sum 1
# 4. the pin sha shape check dropped -> a malformed pinned checksum is accepted
mutant sha-shape-dropped "$prep" '[[ "$want" =~ ^[0-9a-f]{64}$ ]] ||' 'true ||' fx_bad_sha_pin 2
if [[ $bad -eq 0 ]]; then echo "grype-db-pin-selftest: $ok ok, 0 failed"; else echo "grype-db-pin-selftest: $ok ok, $bad failed"; exit 1; fi
