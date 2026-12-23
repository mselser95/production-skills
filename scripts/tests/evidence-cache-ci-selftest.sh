#!/usr/bin/env bash
# evidence-cache-ci-selftest.sh -- proves the CI MODE of the suite cache in scripts/evidence-record.sh (batch 8).
# CI mode is GATE_CACHE_CI=1 AND an explicit GATE_CACHE=readonly|verify. Only then may a recorded run (a run id, CI set)
# serve a suite from the cache. A hit is ATTESTED, never executed: it is written to cache-hits.tsv beside the results
# file and NEVER to results.tsv. Every other combination under CI (GATE_CACHE unset, on, off, a GATE_CACHE_CI that is not
# exactly 1, a recorded gate) executes. A miss executes through run-once.sh and writes its executed line; readonly stores
# nothing. The cache itself is proven by gate-run-cached-selftest.sh; this proves the CI wiring.
# Usage: evidence-cache-ci-selftest.sh [--mutations]   (env CICACHE_ER_SUBJECT, CICACHE_CI_SUBJECT, CICACHE_ONLY: used by --mutations)
# provenance: candidate; ttl: 2027-03-05; pinning: true
# Hermetic: scratch git repos holding the REAL run-once.sh and gate-run-cached.sh, a copy of evidence-record.sh whose suite
# lists are replaced by one fake suite. HOME and XDG_CACHE_HOME are scratch; no network; stdin from /dev/null.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail

case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
root=$(cd "$here/../.." && pwd)
SELF="$here/${BASH_SOURCE[0]##*/}"
ER_SUBJECT=${CICACHE_ER_SUBJECT:-$root/scripts/evidence-record.sh}
WRAPPER=$root/scripts/gate-run-cached.sh
CI_SUBJECT=${CICACHE_CI_SUBJECT:-$root/scripts/suite-inputs-ci.sh}
[ -r "$ER_SUBJECT" ] && [ -r "$WRAPPER" ] && [ -r "$root/scripts/run-once.sh" ] || { echo "cicache: subject scripts missing" >&2; exit 2; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset EVIDENCE_RESULTS EVIDENCE_RUN_ID EVIDENCE_IN_GATE EVIDENCE_MAX_AGE EVIDENCE_CLEAN_ENV MAKEFLAGS MFLAGS CI GITHUB_ACTIONS \
  GATE_CACHE GATE_CACHE_CI GATE_CACHE_DIR GATE_CACHE_LOG GATE_CACHE_EPOCH XDG_CACHE_HOME

T=$(mktemp -d "${TMPDIR:-/tmp}/evidence-cache-ci.XXXXXX") || exit 2
cleanup() { case $T in */evidence-cache-ci.*) rm -rf -- "$T" ;; esac; }
trap cleanup EXIT
mkdir -p "$T/home" "$T/tmp"; export HOME="$T/home" TMPDIR="$T/tmp"

CASES=0; FAILED=0
check() { CASES=$((CASES+1)); if [ "$2" = "$3" ]; then printf '  ok   %-70s %s\n' "$1" "$3"
  else printf '  FAIL %-70s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED+1)); fi; }
[ -n "${MUT_INNER:-}" ] && check() { CASES=$((CASES+1)); if [ "$2" = "$3" ]; then printf '  ok   %-70s %s\n' "$1" "$3"; else printf '  FAIL %-70s expected=%s actual=%s\n' "$1" "$2" "$3"; exit 1; fi; } # default-run mutation: stop at the first case that kills it, do not run the whole suite
capped() { perl -e 'alarm shift; exec @ARGV' "$@"; }

SUITE=scripts/tests/fake-selftest.sh
TABLE="  \"$SUITE|$SUITE scripts/gate-run-cached.sh scripts/run-once.sh scripts/evidence-record.sh\""
mkrec() { # DEST: evidence-record.sh with the suite lists replaced by the one fake suite and the real table shape
  TBL=$TABLE awk '
    /^(GATES|SUITE_GLOBS|SUITE_TEMPLATE|SUITE_REQUIRED|CACHED_SUITES)=\(/ {
      match($0, /^[A-Z_]+/); n = substr($0, 1, RLENGTH)
      if (n == "GATES") { print; next }
      print n "=("
      if (n == "SUITE_GLOBS") print "  '"'"'scripts/tests/*-selftest.sh'"'"' '"'"'prod-new/modules/*/scripts/tests/*-selftest.sh'"'"'"
      if (n == "CACHED_SUITES") print ENVIRON["TBL"]
      print ")"; skip = 1; next }
    skip { if ($0 ~ /^\)/) skip = 0; next }
    { print }' "$ER_SUBJECT" > "$1"
}
newcase() { # NAME: C R, a committed scratch repo; $C/count has one line per execution of the fake suite
  C="$T/$1"; R="$C/repo"
  case $C in "$T"/?*) rm -rf -- "$C" ;; esac
  mkdir -p "$R/scripts/tests" "$C/xdg" "$C/ev"; : > "$C/count"
  export XDG_CACHE_HOME="$C/xdg"
  cp "$root/scripts/run-once.sh" "$R/scripts/run-once.sh"; cp "$WRAPPER" "$R/scripts/gate-run-cached.sh"
  mkrec "$R/scripts/evidence-record.sh"
  printf '#!/usr/bin/env bash\necho x >> "%s"\necho "5 ok, 0 failed"\nexit 0\n' "$C/count" > "$R/$SUITE"
  ( cd "$R" && git init -q . && git add -A && git commit -qm base ) >/dev/null 2>&1
}
cnt() { local n=0; while IFS= read -r _; do n=$((n + 1)); done < "$C/count"; echo "$n"; }
er() { # [VAR=value ...]: the recorder, a run id r1 and a results file in $C/ev unless the caller says otherwise
  ( cd "$R" && capped 60 env EVIDENCE_RUN_ID=r1 EVIDENCE_RESULTS="$C/ev/results.tsv" "$@" bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err"
  RC=$?; OUT=$(<"$C/out")
}
suiteline() { local want; printf -v want '  %-52s %s' fake-selftest.sh "$1"; if [[ "$OUT" == *"$want"* ]]; then echo yes; else echo no; fi; }
nlines() { if [ -f "$1" ]; then local n=0; while IFS= read -r _; do n=$((n+1)); done < "$1"; echo "$n"; else echo 0; fi; }
entries() { find "$C/xdg" -type f \( -name '[0-9a-f]*' -o -name '.entry.*' \) 2>/dev/null | wc -l | tr -d ' '; }
warm() { er GATE_CACHE=on EVIDENCE_RUN_ID=; } # one executed run with no run id, no CI: the entry the CI cases may hit
RES() { echo "$C/ev/results.tsv"; }
HITS() { echo "$C/ev/cache-hits.tsv"; }
hitkey() { local k; k=$(<"$(HITS)"); k=${k#*$'\t'*$'\t'}; echo "${k%%$'\t'*}"; }

t_hit() { # a CI-mode HIT: cached, not executed, attested in the sidecar and absent from results.tsv
  newcase hit; warm
  check "warm: executed once" "0 1 yes" "$RC $(cnt) $(suiteline ok)"
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1 GITHUB_ACTIONS=true
  check "CI mode readonly: served as cached, the suite did not run" "0 1 yes" "$RC $(cnt) $(suiteline cached)"
  check "the hit is NOT a results line (no executed line for it)" "0" "$(nlines "$(RES)")"
  check "the hit is ONE attested record: suite, key, run id, mode" "1 v1	scripts/tests/fake-selftest.sh	$(hitkey)	r1	readonly" "$(nlines "$(HITS)") $(<"$(HITS)")"
  check "the recorded key is 12 hex" "yes" "$([[ "$(hitkey)" =~ ^[0-9a-f]{12}$ ]] && echo yes || echo no)"
  # the count the warm run stored comes back with the HIT, beside the hit record: the trend gate reads it instead of re-running the suite
  check "the hit carries the stored count: ONE cache-counts record (suite, key, run id, count)" "1 v1	scripts/tests/fake-selftest.sh	$(hitkey)	r1	5" "$(nlines "$C/ev/cache-counts.tsv") $(<"$C/ev/cache-counts.tsv")"
}
t_hosttools() { # a count that depends on root, the installed locales or perl/pgrep must not be served to a runner that differs in them: they are keyed
  newcase hosttools
  check "the cache key covers uid, installed locales and perl/pgrep (three --tool words)" 3 "$(grep -oE -e '--tool "(id|locale|command)\\\$\{IFS\}' "$R/scripts/evidence-record.sh" | wc -l | tr -d ' ')"
}
t_hit_old_entry() { # an entry stored before counts existed (no count line) is not served: the suite RUNS in the shard, where its tools are
  newcase holdentry; warm
  local f; f=$(find "$C/xdg" -type f -name '[0-9a-f]*' | head -1)
  sed -e 's/^gate-cache-entry v2/gate-cache-entry v1/' -e '/^count=/d' "$f" > "$f.new"; mv "$f.new" "$f"
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1 GITHUB_ACTIONS=true
  check "old-format entry: executed (ok), not served" "0 2 yes" "$RC $(cnt) $(suiteline ok)"
  check "old-format entry: an executed results line, no hit record, no cache count" "1 0 0" "$(nlines "$(RES)") $(nlines "$(HITS)") $(nlines "$C/ev/cache-counts.tsv")"
}
t_miss() { # a CI-mode MISS executes through run-once (an executed line) and readonly stores nothing
  newcase miss; warm
  printf '# edited\n' >> "$R/$SUITE"; ( cd "$R" && git add -A && git commit -qm edit ) >/dev/null 2>&1
  local e0; e0=$(entries)
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "CI mode, input changed: executed (ok), not served" "0 2 yes" "$RC $(cnt) $(suiteline ok)"
  check "the miss wrote ONE executed results line for the suite, no hit record" "1 0" "$(nlines "$(RES)") $(nlines "$(HITS)")"
  check "readonly stored nothing" "$e0" "$(entries)"
}
t_verify() { # verify RE-EXECUTES a hit (CACHE LIE detection): that is an executed line, never an attested hit
  newcase verify; warm
  er GATE_CACHE=verify GATE_CACHE_CI=1 CI=1
  check "CI mode verify: the suite RAN again on the hit, reported ok" "0 2 yes" "$RC $(cnt) $(suiteline ok)"
  check "CI mode verify: ONE executed results line, NO attested hit record" "1 0" "$(nlines "$(RES)") $(nlines "$(HITS)")"
}
t_unset() { # the dangerous default: CI mode requested but GATE_CACHE unset, on or off: never a hit
  newcase unset; warm
  er GATE_CACHE_CI=1 CI=1
  check "CI, GATE_CACHE UNSET, GATE_CACHE_CI=1: executed, never served" "0 2 yes 0" "$RC $(cnt) $(suiteline ok) $(nlines "$(HITS)")"
  er GATE_CACHE=on GATE_CACHE_CI=1 CI=1
  check "CI, GATE_CACHE=on, GATE_CACHE_CI=1: executed, never served" "0 3 yes 0" "$RC $(cnt) $(suiteline ok) $(nlines "$(HITS)")"
  er GATE_CACHE=off GATE_CACHE_CI=1 CI=1
  check "CI, GATE_CACHE=off, GATE_CACHE_CI=1: executed, never served" "0 4 yes 0" "$RC $(cnt) $(suiteline ok) $(nlines "$(HITS)")"
}
t_flag() { # GATE_CACHE_CI must be exactly 1; readonly alone under CI keeps the old refusal
  newcase flag; warm
  er GATE_CACHE=readonly GATE_CACHE_CI=true CI=1
  check "GATE_CACHE_CI=true (not 1): executed, never served" "0 2 yes 0" "$RC $(cnt) $(suiteline ok) $(nlines "$(HITS)")"
  er GATE_CACHE=readonly CI=1
  check "readonly under CI without GATE_CACHE_CI: executed, never served" "0 3 yes 0" "$RC $(cnt) $(suiteline ok) $(nlines "$(HITS)")"
  check "that refusal is announced on stderr" "yes" "$([[ "$(<"$C/err")" == *"gate-cache: not used: EVIDENCE_RUN_ID is set"* ]] && echo yes || echo no)"
}
t_ingate() { # a recorder nested inside a recorded gate never uses the cache, CI mode or not
  newcase ingate; warm
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1 EVIDENCE_IN_GATE=1
  check "CI mode inside a gate: executed, never served" "0 2 yes 0" "$RC $(cnt) $(suiteline ok) $(nlines "$(HITS)")"
}

# ---- the DERIVED rule: a suite is cached when it has a MEASURED row (no `.`) in benchmarks/suite-inputs.tsv ----
# newcase2 builds a scratch repo whose recorder has an EMPTY CACHED_SUITES, so the only source of inputs is the tsv:
#   fake-selftest.sh  row `data/in.txt`  (reads data/in.txt)   dot-selftest.sh  row `.`   norow-selftest.sh  no row at all
# data/other.txt is committed and declared by nobody. Every suite appends one line to $C/count.<name> per execution.
newcase2() { # NAME
  local s
  C="$T/$1"; R="$C/repo"
  case $C in "$T"/?*) rm -rf -- "$C" ;; esac
  mkdir -p "$R/prod-new/modules/m1/scripts/tests" "$R/scripts/tests" "$R/benchmarks" "$R/data" "$C/xdg" "$C/ev"; : > "$C/count"
  export XDG_CACHE_HOME="$C/xdg"
  cp "$root/scripts/run-once.sh" "$R/scripts/run-once.sh"; cp "$WRAPPER" "$R/scripts/gate-run-cached.sh"
  cp "$root/scripts/suite-inputs-check.sh" "$R/scripts/suite-inputs-check.sh"
  ( TABLE=""; mkrec "$R/scripts/evidence-record.sh" )
  printf 'one\n' > "$R/data/in.txt"; printf 'other\n' > "$R/data/other.txt"
  for s in fake dot norow; do
    printf '#!/usr/bin/env bash\necho x >> "%s"\n[ -f data/in.txt ] && read -r _ < data/in.txt\n[ -f data/flag-%s.txt ] && exit 1\necho "3 ok, 0 failed"\nexit 0\n' "$C/count.$s" "$s" > "$R/prod-new/modules/m1/scripts/tests/$s-selftest.sh"; : > "$C/count.$s"
  done
  printf '#!/usr/bin/env bash\necho x >> "%s"\necho "3 ok, 0 failed"\nexit 0\n' "$C/count.outside" > "$R/scripts/tests/outside-selftest.sh"; : > "$C/count.outside"
  printf '# test table\nscripts/tests/outside-selftest.sh\tdata/in.txt\nprod-new/modules/m1/scripts/tests/fake-selftest.sh\tdata/in.txt\nprod-new/modules/m1/scripts/tests/dot-selftest.sh\t.\n' > "$R/benchmarks/suite-inputs.tsv"
  ( cd "$R" && git init -q . && git add -A && git commit -qm base ) >/dev/null 2>&1
}
cnt2() { local n=0; while IFS= read -r _; do n=$((n + 1)); done < "$C/count.$1"; echo "$n"; }
line2() { local want; printf -v want '  %-52s %s' "$1-selftest.sh" "$2"; if [[ "$OUT" == *"$want"* ]]; then echo yes; else echo no; fi; }
commit2() { ( cd "$R" && git add -A && git commit -qm "$1" ) >/dev/null 2>&1; }
listing() { ( cd "$C/xdg" && find . -type f ! -name hits.log | sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(cksum < "$f")"; done ); }

t_dhit() { # (a) unchanged declared inputs: the second run is a HIT and the suite's command did NOT run
  newcase2 dhit; warm
  check "warm: the measured suite executed once" "0 1 yes" "$RC $(cnt2 fake) $(line2 fake ok)"
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "derived row, inputs unchanged: HIT, the suite did not run (side-effect file)" "0 1 yes" "$RC $(cnt2 fake) $(line2 fake cached)"
}
t_dmiss() { # (b) one byte changed in a declared input: MISS, runs; (e) readonly stores nothing
  newcase2 dmiss; warm
  printf 'x' >> "$R/data/in.txt"; commit2 edit
  local before; before=$(listing)
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "one byte changed in a declared input: MISS, executed" "0 2 yes" "$RC $(cnt2 fake) $(line2 fake ok)"
  check "readonly never wrote the store (listing + checksums identical)" "$before" "$(listing)"
}
t_dout() { # (c) a change OUTSIDE the declared inputs is still a HIT (that is the point of narrow rows)
  newcase2 dout; warm
  printf 'changed\n' > "$R/data/other.txt"; commit2 other
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "change outside the declared inputs: still a HIT, did not run" "0 1 yes" "$RC $(cnt2 fake) $(line2 fake cached)"
}
t_dmulti() { # a row with TWO pathspecs: a change under EITHER is a MISS (keying only the first pathspec is a wrong cache hit), unchanged is a HIT
  newcase2 dmulti; local M=prod-new/modules/m1/scripts/tests
  printf '# test table\nscripts/tests/outside-selftest.sh\tdata/in.txt\n%s/fake-selftest.sh\tdata/in.txt\tdata/other.txt\n%s/dot-selftest.sh\t.\n' "$M" "$M" > "$R/benchmarks/suite-inputs.tsv"; commit2 tworows
  warm
  check "two-pathspec row, warm: executed once" "0 1 yes" "$RC $(cnt2 fake) $(line2 fake ok)"
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "two-pathspec row, nothing changed: HIT, did not run" "0 1 yes" "$RC $(cnt2 fake) $(line2 fake cached)"
  printf 'x' >> "$R/data/other.txt"; commit2 second
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "a file under the SECOND pathspec changed: MISS, executed" "0 2 yes" "$RC $(cnt2 fake) $(line2 fake ok)"
  ( cd "$R" && git reset -q --hard HEAD~1 ) >/dev/null 2>&1; printf 'x' >> "$R/data/in.txt"; commit2 first
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "a file under the FIRST pathspec changed: MISS, executed" "0 3 yes" "$RC $(cnt2 fake) $(line2 fake ok)"
}
t_dverify() { # (f) verify re-runs a hit: a suite that now fails (an undeclared flag file) is exit 118 inside the wrapper and RED here
  newcase2 dverify; warm
  : > "$R/data/flag-fake.txt"
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "contrast: readonly serves the stale hit (the lie verify exists to catch)" "0 yes" "$RC $(line2 fake cached)"
  er GATE_CACHE=verify GATE_CACHE_CI=1 CI=1
  check "verify, suite now fails on a hit: the recorder run is RED (exit 118 reported)" "1 yes" "$RC $([[ "$OUT" == *"gate-cache: exit 118"* ]] && echo yes || echo no)"
}
t_ddot() { # (g) a `.` row means unmeasured: executed every time, never a hit
  newcase2 ddot; warm
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "a . row is executed again under CI readonly (not served)" "0 2 yes" "$RC $(cnt2 dot) $(line2 dot ok)"
}
t_dnorow() { # (h) a suite with NO row is never cached: it runs every time
  newcase2 dnorow; warm
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "a suite with no row is executed again (design: uncached)" "0 2 yes" "$RC $(cnt2 norow) $(line2 norow ok)"
}
t_dslice() { # a MEASURED row outside prod-new/modules/*/scripts/tests/ is cached too: the rule is the row, not the directory
  newcase2 dslice; warm
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "a measured row outside the module-local glob is served from the cache (HIT, the suite did not run)" "0 1 yes" "$RC $(cnt2 outside) $(line2 outside cached)"
}
t_doptwatch() { # a row's pathspec marked `#optional-watch` that matches nothing (make's RCS, rustup's .cargo) is keyed by PRESENCE, not refused (117): HIT while absent, MISS once it exists
  newcase2 doptwatch
  printf '#optional-watch\t.cargo\nprod-new/modules/m1/scripts/tests/fake-selftest.sh\tdata/in.txt\t.cargo\n' > "$R/benchmarks/suite-inputs.tsv"; commit2 optwatch; warm
  check "an absent #optional-watch pathspec: the suite is keyed and executed once (not refused)" "0 1 yes" "$RC $(cnt2 fake) $(line2 fake ok)"
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "the absent watch does not change the key: the second run is a HIT" "0 1 yes" "$RC $(cnt2 fake) $(line2 fake cached)"
  mkdir -p "$R/.cargo"; printf 'x\n' > "$R/.cargo/config.toml"; commit2 creates
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "creating the watched path changes the key: a MISS, the suite runs again" "0 2 yes" "$RC $(cnt2 fake) $(line2 fake ok)"
}
t_dguard() { # (d) the guard for (c): suite-inputs-check fails a suite that reads a file no pathspec of its row covers
  if ! command -v strace >/dev/null 2>&1; then echo "  SKIP guard: strace is not installed here (not counted; run it in the CI image)"; return 0; fi
  newcase2 dguard
  printf '#!/usr/bin/env bash\nread -r _ < data/in.txt\nread -r _ < data/other.txt\necho "3 ok, 0 failed"\n' > "$R/prod-new/modules/m1/scripts/tests/fake-selftest.sh"; printf '# test table\nprod-new/modules/m1/scripts/tests/fake-selftest.sh\tprod-new/modules/m1/scripts/tests/fake-selftest.sh\tdata/in.txt\ttool:bash\n' > "$R/benchmarks/suite-inputs.tsv"; commit2 reads-other
  local o rc; o=$(cd "$R" && capped 120 bash scripts/suite-inputs-check.sh prod-new/modules/m1/scripts/tests/fake-selftest.sh </dev/null 2>&1); rc=$?
  check "suite-inputs-check: an undeclared read of data/other.txt fails the row" "2 yes" "$rc $([[ "$o" == *UNDECLARED*data/other.txt* ]] && echo yes || echo no)"
  printf '# test table\nprod-new/modules/m1/scripts/tests/fake-selftest.sh\tprod-new/modules/m1/scripts/tests/fake-selftest.sh\tdata/in.txt\tdata/other.txt\ttool:bash\n' > "$R/benchmarks/suite-inputs.tsv"
  o=$(cd "$R" && capped 120 bash scripts/suite-inputs-check.sh prod-new/modules/m1/scripts/tests/fake-selftest.sh </dev/null 2>&1); rc=$?
  check "contrast: declaring it makes the same suite pass the check" "0" "$rc"
}
# ---- the ATTEST accepts a cache hit (blocker 1): shards in CI readonly mode, then --attest on the collected evidence ----
mkrec3() { # DEST: the real recorder with ONE aggregate gate, the module-local and scripts/tests globs, an empty CACHED_SUITES (the tsv decides)
  R_GATES='  "probe-selftests|bash gates/agg.sh"' R_GLOBS="  'prod-new/modules/*/scripts/tests/*-selftest.sh'
  'scripts/tests/*-selftest.sh'" awk '
    /^(GATES|SUITE_GLOBS|SUITE_TEMPLATE|SUITE_REQUIRED|CACHED_SUITES)=\(/ { match($0, /^[A-Z_]+/); n = substr($0, 1, RLENGTH); print n "=("
      if (n == "GATES") print ENVIRON["R_GATES"]; if (n == "SUITE_GLOBS") print ENVIRON["R_GLOBS"]; print ")"; skip = 1; next }
    skip { if ($0 ~ /^\)/) skip = 0; next }
    /^(PRE_IDS|POST_IDS|AGG_IDS)=\(/ { match($0, /^[A-Z_]+/); n = substr($0, 1, RLENGTH); print n "=(" (n == "AGG_IDS" ? "probe-selftests" : "") ")"; next }
    { print }' "$ER_SUBJECT" > "$1"
}
newcase3() { # NAME: three module suites (a, b measured; dot unmeasured), warm cache, no run yet
  local s M=prod-new/modules/m1/scripts/tests
  C="$T/$1"; R="$C/repo"
  case $C in "$T"/?*) rm -rf -- "$C" ;; esac
  mkdir -p "$R/$M" "$R/scripts" "$R/benchmarks" "$R/data" "$R/gates" "$C/xdg" "$C/ev"; export XDG_CACHE_HOME="$C/xdg"
  cp "$root/scripts/run-once.sh" "$R/scripts/run-once.sh"; cp "$WRAPPER" "$R/scripts/gate-run-cached.sh"; mkrec3 "$R/scripts/evidence-record.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$R/gates/agg.sh"; printf 'one\n' > "$R/data/in.txt"
  for s in a b dot; do printf '#!/usr/bin/env bash\nread -r _ < data/in.txt\necho "3 ok, 0 failed"\nexit 0\n' > "$R/$M/$s-selftest.sh"; done
  printf '# test table\n%s/a-selftest.sh\tdata/in.txt\n%s/b-selftest.sh\tdata/in.txt\n%s/dot-selftest.sh\t.\n' "$M" "$M" "$M" > "$R/benchmarks/suite-inputs.tsv"
  printf '# w\n%s/a-selftest.sh\t5\n%s/b-selftest.sh\t4\n%s/dot-selftest.sh\t3\n' "$M" "$M" "$M" > "$R/benchmarks/selftest-weights.tsv"
  ( cd "$R" && git init -q . && printf '.evidence/\n.prod/\n' >> .git/info/exclude && git add -A && git commit -qm base ) >/dev/null 2>&1
  ( cd "$R" && capped 60 env GATE_CACHE=on bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/warm.out" 2>&1
}
shards3() { # both shards of a 2-way split, CI readonly mode, run id r1
  local i
  for i in 0 1; do ( cd "$R" && capped 60 env EVIDENCE_RUN_ID=r1 EVIDENCE_RESULTS="$C/ev/results.tsv" GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1 bash scripts/evidence-record.sh --run selftests --shard "$i/2" ) </dev/null >"$C/sh$i.out" 2>&1; done
}
attest3() { # sets ARC (exit code) and AREC (the record text + stderr)
  ( cd "$R" && rm -f .prod/evidence/*.json && capped 60 env CI=1 GATE_CACHE_CI=1 EVIDENCE_RUN_ID=r1 EVIDENCE_RESULTS="$C/ev/results.tsv" bash scripts/evidence-record.sh --attest ) </dev/null >"$C/aout" 2>"$C/aerr"
  ARC=$?; AREC="$(cat "$R"/.prod/evidence/*.json 2>/dev/null) $(<"$C/aerr")"
}
has() { [[ "$AREC" == *"$1"* ]] && echo yes || echo no; }
t_attest() { # hits + executed lines together are enough: attested, with the summary line naming what did not run
  newcase3 attest; shards3; attest3
  check "shards: the two cacheable suites were HIT (2 records), the unmeasured one executed (1 line)" "2 1" "$(nlines "$(HITS)") $(nlines "$(RES)")"
  check "attest on the collected evidence: green, and says what came from the cache" "0 yes yes" "$ARC $(has 'attested from cache: 2 suite(s)') $(has 'attested from cache (NOT executed in this run)')"
  rm -f "$(HITS)"; attest3
  check "sidecar dropped: the attest is RED, the hit suites have no line of this run (not-asked)" "1 yes" "$ARC $(has 'no-line-for-this-id-command-tree-run')"
}
t_attestforged() { # a hit record for a suite the rule does not cache (a `.` row) is a forged or stale sidecar: RED
  newcase3 attestforged; shards3
  printf 'v1\tprod-new/modules/m1/scripts/tests/dot-selftest.sh\t0123456789ab\tr1\treadonly\n' >> "$(HITS)"; attest3
  check "hit record for an uncacheable suite: RED, named" "1 yes" "$ARC $(has 'does not cache')"
}
t_attestkey() { # a well-formed hit record whose key is not the lookup key its shard computed is made up: RED, named
  newcase3 attestkey; shards3
  check "every cacheable suite has its lookup key line (2) next to the hits" "2" "$(nlines "$C/ev/cache-keys.tsv")"
  sed 's/a-selftest.sh\t[0-9a-f]\{12\}/a-selftest.sh\tffffffffffff/' "$(HITS)" > "$C/h.m" && cp "$C/h.m" "$(HITS)"; attest3
  check "a made-up (well-formed) key in a hit record: RED, names the suite and the reason" "1 yes yes" "$ARC $(has 'its cache hit record') $(has 'a-selftest.sh')"
}
t_attestkeyrun() { # the lookup-key line of ANOTHER run must not satisfy a hit: only a key line of THIS run vouches for the record
  newcase3 attestkeyrun; shards3
  sed 's/\tr1$/\tr0/' "$C/ev/cache-keys.tsv" > "$C/k.m" && cp "$C/k.m" "$C/ev/cache-keys.tsv"
  check "the key lines now name another run (r0), the hit records still name r1" "0" "$(grep -c '	r1$' "$C/ev/cache-keys.tsv" || true)"
  attest3
  check "a key line of another run does not vouch for a hit record: RED, names the suite" "1 yes yes" "$ARC $(has 'its cache hit record') $(has 'a-selftest.sh')"
}
t_attestoutside() { # the attest accepts a hit for a measured suite OUTSIDE the module glob (the rule is the row), and still refuses a `.` one
  newcase3 attestoutside
  mkdir -p "$R/scripts/tests"; printf '#!/usr/bin/env bash\nread -r _ < data/in.txt\necho "3 ok, 0 failed"\nexit 0\n' > "$R/scripts/tests/o-selftest.sh"
  printf 'scripts/tests/o-selftest.sh\tdata/in.txt\n' >> "$R/benchmarks/suite-inputs.tsv"; printf 'scripts/tests/o-selftest.sh\t2\n' >> "$R/benchmarks/selftest-weights.tsv"
  ( cd "$R" && git add -A && git commit -qm outside ) >/dev/null 2>&1
  ( cd "$R" && capped 60 env GATE_CACHE=on bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/warm2.out" 2>&1
  shards3; attest3
  check "an outside-the-glob measured suite is a recorded hit and the attest is green" "0 yes" "$ARC $(has 'attested from cache: 3 suite(s)')"
}
t_attestboth() { # an executed line AND a hit record for one suite is contradictory evidence: RED
  newcase3 attestboth; printf 'two\n' > "$R/data/in.txt"; ( cd "$R" && git add -A && git commit -qm edit ) >/dev/null 2>&1; shards3
  local k; k=$(awk -F'\t' '$2 ~ /a-selftest/ { print $3; exit }' "$C/ev/cache-keys.tsv")
  printf 'v1\tprod-new/modules/m1/scripts/tests/a-selftest.sh\t%s\tr1\treadonly\n' "$k" >> "$(HITS)"; attest3
  check "an executed line and a hit record for the same suite: RED" "1 yes" "$ARC $(has 'AND a cache hit record')"
}

# ---- the tracer step (blocker 2): scripts/suite-inputs-ci.sh picks the rows to trace ----
newcase4() { # NAME: a scratch repo with the CI script, two module suites with rows, a base commit tagged base
  local s M=prod-new/modules/m1/scripts/tests
  C="$T/$1"; R="$C/repo"
  case $C in "$T"/?*) rm -rf -- "$C" ;; esac
  mkdir -p "$R/$M" "$R/scripts" "$R/benchmarks" "$R/data"
  cp "$CI_SUBJECT" "$R/scripts/suite-inputs-ci.sh"; cp "$root/scripts/suite-inputs-check.sh" "$R/scripts/"
  : > "$R/scripts/evidence-record.sh"; : > "$R/scripts/gate-run-cached.sh"; : > "$R/scripts/run-once.sh"
  printf 'one\n' > "$R/data/in.txt"; printf 'two\n' > "$R/data/other.txt"
  for s in a b; do printf '#!/usr/bin/env bash\nread -r _ < data/in.txt\necho "3 ok, 0 failed"\nexit 0\n' > "$R/$M/$s-selftest.sh"; done
  printf '# t\n@tools\ttool:bash\n%s/a-selftest.sh\t%s/a-selftest.sh\tdata/in.txt\ttool:bash\n%s/b-selftest.sh\t%s/b-selftest.sh\tdata/other.txt\ttool:bash\n' "$M" "$M" "$M" "$M" > "$R/benchmarks/suite-inputs.tsv"
  ( cd "$R" && git init -q . && git add -A && git commit -qm base && git tag base ) >/dev/null 2>&1
}
cilist() { ( cd "$R" && capped 60 bash scripts/suite-inputs-ci.sh --base base --list 2>&1 </dev/null | sed 's#prod-new/modules/m1/scripts/tests/##' | tr '\n' ' '; ) }
t_cilist() { # which rows are traced: none when nothing relevant changed, the changed one, all when the tsv or the tracer changed
  newcase4 cilist
  check "nothing changed: nothing to trace" "yes" "$([[ "$(cilist)" == *"nothing to trace"* ]] && echo yes || echo no)"
  printf 'x\n' >> "$R/data/in.txt"; ( cd "$R" && git commit -qam in ) >/dev/null 2>&1
  check "a declared input of ONE row changed: only that suite is traced" "a-selftest.sh " "$(cilist)"
  printf 'x\n' >> "$R/data/in.txt"; ( cd "$R" && git reset -q --hard base && printf 'x\n' >> data/third.txt && git add -A && git commit -qm t ) >/dev/null 2>&1
  check "a file no row declares changed: nothing to trace" "yes" "$([[ "$(cilist)" == *"nothing to trace"* ]] && echo yes || echo no)"
  ( cd "$R" && git reset -q --hard base && printf '# c\n' >> benchmarks/suite-inputs.tsv && git commit -qam tsv ) >/dev/null 2>&1
  check "the tsv changed: every cached row is traced" "a-selftest.sh b-selftest.sh " "$(cilist)"
}
t_cishard() { # --shard I/N splits the traced rows (each suite in exactly one shard); a suite outside prod-new/modules is traced too
  newcase4 cishard
  mkdir -p "$R/scripts/tests"; printf '#!/usr/bin/env bash\nread -r _ < data/in.txt\necho "3 ok, 0 failed"\nexit 0\n' > "$R/scripts/tests/c-selftest.sh"
  printf 'scripts/tests/c-selftest.sh\tscripts/tests/c-selftest.sh\tdata/in.txt\ttool:bash\n' >> "$R/benchmarks/suite-inputs.tsv"; ( cd "$R" && git add -A && git commit -qm c && git tag base2 && printf '# c\n' >> benchmarks/suite-inputs.tsv && git commit -qam tsv ) >/dev/null 2>&1
  local all s0 s1 s2
  all=$(cd "$R" && capped 60 bash scripts/suite-inputs-ci.sh --base base2 --list 2>&1 </dev/null | sed 's#prod-new/modules/m1/scripts/tests/##' | tr '\n' ' ')
  check "the tsv changed: a suite outside the module glob is traced with the module ones" "a-selftest.sh b-selftest.sh scripts/tests/c-selftest.sh " "$all"
  s0=$(cd "$R" && capped 60 bash scripts/suite-inputs-ci.sh --base base2 --list --shard 0/2 2>&1 </dev/null | sed 's#prod-new/modules/m1/scripts/tests/##' | tr '\n' ' ')
  s1=$(cd "$R" && capped 60 bash scripts/suite-inputs-ci.sh --base base2 --list --shard 1/2 2>&1 </dev/null | sed 's#prod-new/modules/m1/scripts/tests/##' | tr '\n' ' ')
  check "shard 0/2 and 1/2 together are every traced suite, each once" "a-selftest.sh scripts/tests/c-selftest.sh |b-selftest.sh " "$s0|$s1"
  s2=$(cd "$R" && capped 60 bash scripts/suite-inputs-ci.sh --base base2 --list --shard 2/2 2>&1 </dev/null); local rc=$?
  check "--shard 2/2 (I >= N) is a usage error, exit 2" "2" "$rc"
  s2=$(cd "$R" && capped 60 bash scripts/suite-inputs-ci.sh --base base2 --list --shard 3/4 2>&1 </dev/null | tr '\n' ' ')
  check "a shard with nothing in it says so and exits 0" "yes" "$([[ "$s2" == *"nothing to trace"* ]] && echo yes || echo no)"
}
ci_run() { ( cd "$R" && capped 60 bash scripts/suite-inputs-ci.sh "$@" 2>&1 </dev/null ); }
t_citracerrc() { # the script's exit status IS the tracer's (a stub tracer: no strace needed, never skipped); a tracer that fails must not read as a pass
  newcase4 citracerrc
  printf 'x\n' >> "$R/data/in.txt"; ( cd "$R" && git commit -qam in ) >/dev/null 2>&1
  local t rc; for t in 0 1 2; do printf '#!/usr/bin/env bash\necho "stub tracer: $*"\nexit %s\n' "$t" > "$C/stub$t.sh"
    ( cd "$R" && capped 60 bash scripts/suite-inputs-ci.sh --base base --tracer "$C/stub$t.sh" ) >"$C/out" 2>&1 </dev/null; rc=$?
    check "a tracer exiting $t: the script exits $t" "$t yes" "$rc $([[ "$(<"$C/out")" == *"stub tracer: --tsv"*a-selftest.sh* ]] && echo yes || echo no)"
  done
}
t_ciall() { # the files whose change traces EVERY row: the list as the script declares it, and each one, alone, selects every row in the union of four shards
  newcase4 ciall
  local line f got want i u n=0
  line=$(grep -F 'git diff --quiet "$mb" HEAD --' "$R/scripts/suite-inputs-ci.sh"); line=${line#*HEAD -- }; line=${line%%;*}; line=${line//\"\$tsv\"/benchmarks/suite-inputs.tsv}
  want="benchmarks/suite-inputs.tsv scripts/suite-inputs-check.sh scripts/evidence-record.sh scripts/gate-run-cached.sh scripts/run-once.sh scripts/suite-inputs-ci.sh"
  check "the shared-input list names exactly the tsv, the tracer, the recorder, the wrapper, run-once and this script" "$want" "$line"
  for f in $line; do
    ( cd "$R" && git reset -q --hard base && printf '# c\n' >> "$f" && git commit -qam "touch $f" ) >/dev/null 2>&1
    u=""; for i in 0 1 2 3; do u+=$(ci_run --base base --list --shard "$i/4" | grep -v '^suite-inputs-ci:' | sed 's#prod-new/modules/m1/scripts/tests/##' | tr '\n' ' '); done
    got=$(printf '%s\n' $u | sort | tr '\n' ' ')
    check "only $f changed: both rows are traced, once each, across the four shards" "a-selftest.sh b-selftest.sh " "$got"
  done
}
t_citrace() { # the step is RED naming the file when a suite reads something its row does not declare (needs strace; a missing strace is exit 2)
  if ! command -v strace >/dev/null 2>&1; then echo "  SKIP citrace: strace is not installed here (not counted; the CI job installs it)"; return 0; fi
  newcase4 citrace
  printf '#!/usr/bin/env bash\nread -r _ < data/in.txt\nread -r _ < data/other.txt\necho "3 ok, 0 failed"\nexit 0\n' > "$R/prod-new/modules/m1/scripts/tests/a-selftest.sh"; ( cd "$R" && git commit -qam leak ) >/dev/null 2>&1
  local o rc; o=$(cd "$R" && capped 120 bash scripts/suite-inputs-ci.sh --base base 2>&1 </dev/null); rc=$?
  check "a changed cached suite that reads an undeclared file: RED, names the file" "2 yes" "$rc $([[ "$o" == *UNDECLARED*data/other.txt* ]] && echo yes || echo no)"
}

t_shardbig() { # an oversized I or N is the script's own message and exit 2, not bash's "integer expected"
  newcase4 shardbig
  local o rc a
  for a in 99999999999999999999/4 0/99999999999999999999 99999999999999999999999999/99999999999999999999999999; do
    o=$(ci_run --base base --list --shard "$a"); rc=$?
    check "--shard $a: exit 2 with the script's message" "2 yes" "$rc $([[ "$o" == suite-inputs-ci:\ --shard* && "$o" != *"integer expected"* ]] && echo yes || echo no)"
  done
}
t_shardzero() { # I/N are plain decimals: a leading zero (bash reads 08 as octal and aborts the filter, which then lists EVERY suite) is a usage error, exit 2, nothing listed
  newcase4 shardzero
  local o rc a
  for a in 08/4 1/08 00/4 0/08 4/4 1/0 a/4 1/ /4 -1/4; do
    o=$(ci_run --all --list --shard "$a"); rc=$?
    check "--shard $a: exit 2, the script's message, no suite listed" "2 yes" "$rc $([[ "$o" == suite-inputs-ci:\ --shard* && "$o" != *selftest.sh* && "$o" != *"value too great"* ]] && echo yes || echo no)"
  done
  for a in 0/4 3/4 1/2; do
    o=$(ci_run --all --list --shard "$a"); rc=$?
    check "--shard $a still works (exit 0, no usage error)" "0 yes" "$rc $([[ "$o" != *"--shard wants"* && "$o" != *"value too great"* ]] && echo yes || echo no)"
  done
}
t_shardempty() { # --shard given with an EMPTY value (an unset CI matrix variable), or as the last argument with none, is a usage error, exit 2, nothing listed; no --shard lists everything
  newcase4 shardempty
  local o rc
  o=$(ci_run --all --list --shard ''); rc=$?
  check "--shard '' (empty value): exit 2, the script's message, no suite listed" "2 yes" "$rc $([[ "$o" == *"got an empty value"* && "$o" != *selftest.sh* ]] && echo yes || echo no)"
  o=$(ci_run --all --list --shard); rc=$?
  check "--shard as the last argument (no value): exit 2, no suite listed" "2 yes" "$rc $([[ "$o" == suite-inputs-ci:\ --shard* && "$o" != *selftest.sh* ]] && echo yes || echo no)"
  o=$(ci_run --all --list --shard 0/0); rc=$?
  check "--shard 0/0: exit 2 and the message says the denominator must be >= 1" "2 yes" "$rc $([[ "$o" == *"denominator N >= 1"* && "$o" != *"leading zero"* ]] && echo yes || echo no)"
  o=$(ci_run --all --list); rc=$?
  check "no --shard at all still lists the suites (exit 0)" "0 yes" "$rc $([[ "$o" == *selftest.sh* ]] && echo yes || echo no)"
}
CASE_LIST="hit hit_old_entry hosttools miss verify unset flag ingate dhit dmiss dout dverify ddot dnorow dslice doptwatch dguard attest attestforged attestkey attestkeyrun attestoutside attestboth cilist cishard citracerrc ciall citrace dmulti shardbig shardzero shardempty"

run_cases() {
  local c
  for c in ${CICACHE_ONLY:-$CASE_LIST}; do "t_$c"; done
  echo "$((CASES-FAILED)) ok, $FAILED failed"
  [ "$CASES" -gt 0 ] || exit 2
  [ "$FAILED" -eq 0 ]
}

MUTATIONS='ci-flag-not-required@@cicond=  :@@flag hit
ci-any-gate-cache-mode@@cimodes=  return 0@@unset flag
ci-mode-never-lifts-the-refusal@@cilift=  :@@hit verify
hit-not-recorded@@cirecord=      :@@hit
hit-count-not-recorded@@cicount=  :@@hit
host-tools-not-keyed@@hosttools=  :@@hosttools
optional-watch-not-read@@optwatch=    :@@doptwatch
absent-watch-refused@@optabsent=    if false; then@@doptwatch
hit-recorded-as-executed@@cisink=  printf "v3\t%s\t%s\n" "$1" "$key" >>"${EVIDENCE_RESULTS:-.evidence/results.tsv}"@@hit
in-gate-check-removed@@ingate=  :@@ingate
dot-row-accepted@@tsvdot=  :@@ddot
no-row-accepted@@tsvnorow=  :@@dnorow
readonly-upgraded-to-on@@modepass=      tl=$(GATE_CACHE=on bash scripts/gate-run-cached.sh "${WARGS[@]}" </dev/null 2>"$ef"); rc=$?@@dmiss
verify-downgraded-to-readonly@@modepass=      tl=$(GATE_CACHE=readonly bash scripts/gate-run-cached.sh "${WARGS[@]}" </dev/null 2>"$ef"); rc=$?@@dverify
outside-rows-refused@@slice=  case "$1" in prod-new/modules/*/scripts/tests/*-selftest.sh) ;; *) return 1 ;; esac@@dslice
attest-refuses-outside-rows@@slice2=  case "$1" in prod-new/modules/*/scripts/tests/*-selftest.sh) ;; *) return 1 ;; esac@@attestoutside
key-line-of-another-run-accepted@@keyrun=  kk=""; [[ ! -f "$kf" ]] || kk=$(awk -F'\''\t'\'' -v t="$1" -v run="$EVIDENCE_RUN_ID" '\''NF == 4 && $1 == "v1" && $2 == t { print $3 }'\'' "$kf") # MUT:keyrun@@attestkeyrun
attest-ignores-hits@@hitused=    if false; then@@attest
forged-record-accepted@@hitforged=    :@@attestforged
key-compare-removed@@keycmp=  :@@attestkey
both-evidence-accepted@@hitboth=      :@@attestboth
derived-rule-removed@@tsvlookup=  return 1@@dhit dout
only-first-pathspec-keyed@@sub:ws=("${ROW[@]:1}" "$1" scripts/run-once.sh=>ws=("${ROW[@]:1:1}" "$1" scripts/run-once.sh@@dmulti
sic-tracer-status-swallowed@@sub:exec bash "$tracer" --tsv "$tsv" ${suites[@]+"${suites[@]}"}=>bash "$tracer" --tsv "$tsv" ${suites[@]+"${suites[@]}"} || true; exit 0@@citracerrc
sic-recorder-not-a-shared-input@@sub: scripts/evidence-record.sh scripts/gate-run-cached.sh=> scripts/gate-run-cached.sh@@ciall
sic-shard-huge-number-unguarded@@sub:[ ${#shard} -le 19 ]=>true@@shardbig
sic-shard-leading-zero-accepted@@sub:in 0/[1-9]*|[1-9]*/[1-9]*) ;;=>in *) ;;@@shardzero
sic-shard-flag-seen-not-tracked@@sub:shard=$2; shardset=1; shift 2=>shard=$2; shift 2@@shardempty
sic-shard-empty-message-removed@@sub:[ -n "$shard" ] || { echo "suite-inputs-ci: --shard wants I/N, got an empty value" >&2; exit 2; }=>:@@shardempty'

mutate_sub() { # file OLD=>NEW: replace the one literal occurrence (a mutant of a script that carries no marker); anything but exactly one hit leaves the file alone
  local f=$1 old=${2%%=>*} new=${2#*=>} n
  n=$(OLD=$old awk '{ s = $0; while ((i = index(s, ENVIRON["OLD"])) > 0) { c++; s = substr(s, i + length(ENVIRON["OLD"])) } } END { print c + 0 }' "$f")
  [ "$n" = 1 ] || return 0
  OLD=$old NEW=$new awk '{ i = index($0, ENVIRON["OLD"]); if (i > 0) $0 = substr($0, 1, i - 1) ENVIRON["NEW"] substr($0, i + length(ENVIRON["OLD"])); print }' "$f" > "$f.m" && mv "$f.m" "$f"
}
mutate_line() { # file id replacement
  REPL=$3 ID=$2 awk '{ if (index($0, "# MUT:" ENVIRON["ID"]) && $0 ~ ("# MUT:" ENVIRON["ID"] "( |$)")) print ENVIRON["REPL"]; else print }' "$1" > "$1.m" && mv "$1.m" "$1"
}
run_mutations() {
  local line id spec mid repl cases d out base src fn sel red=0 bad=0
  mkdir -p "$T/mut"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    id=${line%%@@*}; line=${line#*@@}; spec=${line%%@@*}; cases=${line#*@@}
    [ -z "${MUT_ONLY:-}" ] || [ "$id" = "$MUT_ONLY" ] || continue # default run: only the one mutation
    mid=${spec%%=*}; repl=${spec#*=}
    d="$T/mut/$id"; mkdir -p "$d"; src=$ER_SUBJECT; fn=evidence-record.sh; sel=CICACHE_ER_SUBJECT
    case $id in sic-*) src=$CI_SUBJECT; fn=suite-inputs-ci.sh; sel=CICACHE_CI_SUBJECT ;; esac
    cp "$src" "$d/$fn"
    case $spec in sub:*) mutate_sub "$d/$fn" "${spec#sub:}" ;; *) mutate_line "$d/$fn" "$mid" "$repl" ;; esac
    if cmp -s "$src" "$d/$fn"; then printf 'ERROR %-30s mutation did not change the script (marker missing?)\n' "$id"; bad=$((bad + 1)); continue; fi
    if ! /bin/bash -n "$d/$fn" 2>"$d/syntax"; then printf 'ERROR %-30s mutant does not parse: %s\n' "$id" "$(head -1 "$d/syntax")"; bad=$((bad + 1)); continue; fi
    out=$(env "$sel=$d/$fn" CICACHE_ONLY="$cases" bash "$SELF" 2>&1 </dev/null); base=$?
    if [ "$base" -eq 1 ]; then printf 'RED   %-30s %s\n' "$id" "$(printf '%s\n' "$out" | grep '^  FAIL' | head -1 | cut -c1-120)"; red=$((red + 1))
      echo "MUTATION-RED: $id"
    else printf 'GREEN %-30s case(s) [%s] still pass: that condition is unguarded\n' "$id" "$cases"; bad=$((bad + 1)); fi
  done <<EOF
$MUTATIONS
EOF
  printf '%s RED, %s not RED\n' "$red" "$bad"
  [ "$bad" -eq 0 ]
}

if [ "${1:-}" = "--mutations" ]; then
  all=$(awk -F'@@' 'NF { printf "%s ", $3 }' <<<"$MUTATIONS")
  [ -z "${MUT_ONLY:-}" ] || all=$(awk -F'@@' -v m="$MUT_ONLY" '$1 == m { print $3 }' <<<"$MUTATIONS")
  CICACHE_ONLY="$all" run_cases >/dev/null || { echo "baseline: the guarding cases fail on the unmutated script" >&2; exit 2; }
  run_mutations
  exit $?
fi
# default run: prove ONE mutation (restricted by MUT_ONLY, its killing case only); MUT_INNER stops the mutated run recursing, a set CICACHE_ONLY is already an inner run
if [ -z "${MUT_INNER:-}" ] && [ -z "${CICACHE_ONLY:-}" ]; then MUT_INNER=1 MUT_ONLY=sic-shard-huge-number-unguarded bash "$SELF" --mutations || { echo "FAIL: default-run mutation sic-shard-huge-number-unguarded not caught"; exit 1; }; fi
run_cases
