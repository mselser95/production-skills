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
if [[ $bad -eq 0 ]]; then echo "grype-db-pin-selftest: $ok ok, 0 failed"; else echo "grype-db-pin-selftest: $ok ok, $bad failed"; exit 1; fi
