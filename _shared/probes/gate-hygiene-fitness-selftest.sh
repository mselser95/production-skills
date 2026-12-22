#!/usr/bin/env bash
# gate-hygiene-fitness-selftest.sh — the verifier of gate-hygiene-fitness.sh,
# scoped to the GREPQ-UNDER-PIPEFAIL rule.
#
# provenance: derived -- from the 2026-11-27 incident recorded in the subject's
# header (a blocking gate, probe-wiring.sh, false-FAILed twice because
# `printf ... | grep -qxF` lost a SIGPIPE race under pipefail). The rule was
# advisory before that; this file is what keeps it failing.
#
# The subject lives in the template (it is vended to scaffolded repos); this
# verifier lives here so `make selftests` runs it, the same arrangement as
# no-unfilled-slots-selftest.sh. Fixtures are built OUTSIDE the repository: the
# subject resolves its root with `git rev-parse --show-toplevel`, and outside a
# repo it falls back to cwd, so every case measures the fixture.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false   # race-classes GITMAINT: no detached `git maintenance` after a fixture commit while the case copies or removes the repo
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SUBJECT="${HYGIENE_SUBJECT:-$root/prod-new/template/scripts/gate-hygiene-fitness.sh}"
[[ -r "$SUBJECT" ]] || { echo "selftest: cannot read $SUBJECT" >&2; exit 2; }

ok=0; failed=0
work="$(mktemp -d "${TMPDIR:-/tmp}/gate-hygiene-fitness-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$work"' EXIT

# run NAME WANT_RC BODY [NEEDLE] -- BODY is the whole fixture script.
run() {
  local name="$1" want="$2" body="$3" needle="${4:-}"
  local d="$work/$name"; rm -rf "$d"; mkdir -p "$d/scripts"
  printf '%s\n' "$body" > "$d/scripts/fixture.sh"
  local out rc why=""
  out=$( cd "$d" && bash "$SUBJECT" scripts 2>&1 ); rc=$?
  (( rc == want )) || why="rc=$rc want=$want"
  if [[ -z "$why" && -n "$needle" ]] && ! grep -qF -- "$needle" <<<"$out"; then
    why="output did not mention '$needle'"
  fi
  if [[ -z "$why" ]]; then printf '  ok    %-62s\n' "$name"; ok=$((ok+1))
  else printf '  FAIL  %-62s %s\n' "$name" "$why"; printf '%s\n' "$out" | sed 's/^/          /' | head -6; failed=$((failed+1)); fi
}

echo "gate-hygiene-fitness selftest (GREPQ-UNDER-PIPEFAIL)"

# 0. GREEN BASELINE: without it every FAIL case below could be the gate failing
#    on everything.
run baseline_clean_script 0 $'#!/usr/bin/env bash\nset -uo pipefail\necho hi' "clean"

# (a) the rule FIRES. rc 1 AND named, so a gate that fails for another reason does not pass here.
run a_pipe_into_grepq 1 $'#!/usr/bin/env bash\nset -o pipefail\nproduce | grep -q x && echo found' "GREPQ-UNDER-PIPEFAIL"
run a_incident_shape 1 $'#!/usr/bin/env bash\nset -uo pipefail\nif ! printf \'%s\\n\' "${PROBES[@]}" | grep -qxF -- "$e"; then exit 2; fi' "GREPQ-UNDER-PIPEFAIL"
run a_combined_flags_set_euo 1 $'#!/usr/bin/env bash\nset -euo pipefail\nproduce | grep -qE "x+"' "GREPQ-UNDER-PIPEFAIL"

# (b) capture, then match the variable: the prescribed form passes.
run b_capture_then_match 0 $'#!/usr/bin/env bash\nset -uo pipefail\nout=$(produce)\nif grep -q x <<<"$out"; then echo found; fi\n[[ $out == *x* ]] && echo found'

# (c) no pipe at all.
run c_grepq_on_file 0 $'#!/usr/bin/env bash\nset -uo pipefail\ngrep -q x some.file && echo found'

# (c2) `||` is not a pipe: two here-string greps joined by || have no writer to kill.
#      The pre-2026-11-27 regex read `|| grep -q` as a pipe (2 of the 4 advisories).
run c2_or_is_not_a_pipe 0 $'#!/usr/bin/env bash\nset -uo pipefail\nif grep -qF a <<<"$o" || grep -qF b <<<"$o"; then echo hit; fi'

# (d) without pipefail the pipeline's status is grep's, so there is no inversion.
run d_no_pipefail 0 $'#!/usr/bin/env bash\nset -u\nproduce | grep -q x && echo found'

# (e) the construct inside a quoted fixture string is data, not code.
run e_quoted_fixture_text 0 $'#!/usr/bin/env bash\nset -uo pipefail\ncheck FIRE "plain pipe" \'go doc ./p | grep -q Foo\''


# ---------------------------------------------------------------------------
# Cases for the one-pass `sed` read (the speed change) and what it must not break.
# Each names the mutation it exists to catch. provenance: candidate -- from the
# independent review of that change; ttl: 2027-06-01; pinning: true for the exact
# line numbers and process counts, which are measured and not ratified properties.
# ---------------------------------------------------------------------------
echo "gate-hygiene-fitness selftest (one-pass strip: alignment, fallback, cleanup, speed)"

pass() { printf '  ok    %-62s\n' "$1"; ok=$((ok+1)); }
fail() { printf '  FAIL  %-62s %s\n' "$1" "$2"; failed=$((failed+1)); }

# fx NAME -- make a fresh fixture dir "$work/NAME" with scripts/; echoes the dir.
fx() { local d="$work/$1"; rm -rf "$d"; mkdir -p "$d/scripts"; printf '%s' "$d"; }

# real tool paths, resolved before any wrapper dir exists.
REAL_SED="$(command -v sed)"; REAL_GREP="$(command -v grep)"; REAL_AWK="$(command -v awk || true)"

# LOCALES -- captured first: `locale -a | grep -q` is the very pipefail race this gate refuses.
LOCALES="$(locale -a 2>/dev/null || true)"
# loc_name WANT -- the installed spelling of a locale (Linux says C.utf8, macOS C.UTF-8), or fail.
loc_name() {
  local want l; want=$(printf '%s' "$1" | tr -d '-' | tr 'A-Z' 'a-z')
  while IFS= read -r l; do
    [[ "$(printf '%s' "$l" | tr -d '-' | tr 'A-Z' 'a-z')" == "$want" ]] && { printf '%s' "$l"; return 0; }
  done <<<"$LOCALES"
  return 1
}

# wrappers NAME -- a dir of counting sed/grep/awk; each appends its name to $HYG_COUNT then execs the real tool.
wrappers() {
  local wd="$work/$1"; mkdir -p "$wd"
  local t real
  for t in sed grep awk; do
    case $t in sed) real=$REAL_SED;; grep) real=$REAL_GREP;; awk) real=$REAL_AWK;; esac
    [[ -n "$real" ]] || continue
    printf '#!/bin/sh\necho %s >> "$HYG_COUNT"\nexec %s "$@"\n' "$t" "$real" > "$wd/$t"; chmod +x "$wd/$t"
  done
  printf '%s' "$wd"
}
count_of() { "$REAL_GREP" -cx "$2" "$1" 2>/dev/null || true; }   # file, tool

# --- lockstep: comment and blank lines must not shift the stripped text. -------
# Catches: the fd-3 read moved after the comment `continue` (an off-by-one that
# every other case here passes by accident, because line 1 is a shebang).
d=$(fx lockstep_before)
printf '%s\n' '#!/usr/bin/env bash' 'set -o pipefail' '# c1' '' '# c2' '   ' 'produce | grep -q x' 'echo ok' '# note' 'produce | grep -qF y' 'echo end' > "$d/scripts/fixture.sh"
out=$( cd "$d" && bash "$SUBJECT" scripts 2>&1 ); rc=$?
if (( rc == 1 )) && grep -qF 'fixture.sh:7 ' <<<"$out" && grep -qF 'fixture.sh:10 ' <<<"$out" && (( $(grep -c GREPQ <<<"$out") == 2 )); then
  pass lockstep_comments_and_blanks_before_trigger; else fail lockstep_comments_and_blanks_before_trigger "rc=$rc: $(grep GREPQ <<<"$out" | tr '\n' '|')"; fi
d=$(fx lockstep_between)
printf '%s\n' 'set -o pipefail' 'produce | grep -q a' '# one' '# two' '# three' '' 'echo mid' 'produce | grep -q b' > "$d/scripts/fixture.sh"
out=$( cd "$d" && bash "$SUBJECT" scripts 2>&1 ); rc=$?
if (( rc == 1 )) && grep -qF 'fixture.sh:2 ' <<<"$out" && grep -qF 'fixture.sh:8 ' <<<"$out" && (( $(grep -c GREPQ <<<"$out") == 2 )); then
  pass lockstep_comments_between_two_triggers; else fail lockstep_comments_between_two_triggers "rc=$rc: $(grep GREPQ <<<"$out" | tr '\n' '|')"; fi

# --- R3: the last line of a file with no trailing newline is scanned. ----------
# Catches: `while read` without `|| [[ -n $line ]]` (the pre-existing blind spot), on the source read AND on fd 3.
d=$(fx nonl_source_rule); printf 'set -o pipefail\necho hi\npkill -x name' > "$d/scripts/fixture.sh"
out=$( cd "$d" && bash "$SUBJECT" scripts 2>&1 ); rc=$?
if (( rc == 1 )) && grep -qF 'fixture.sh:3 ' <<<"$out"; then pass final_line_without_newline_source_rule; else fail final_line_without_newline_source_rule "rc=$rc"; fi
d=$(fx nonl_stripped_rule); printf 'set -o pipefail\necho hi\nproduce | grep -q x' > "$d/scripts/fixture.sh"
out=$( cd "$d" && bash "$SUBJECT" scripts 2>&1 ); rc=$?
if (( rc == 1 )) && grep -qF 'fixture.sh:3 ' <<<"$out"; then pass final_line_without_newline_stripped_rule; else fail final_line_without_newline_stripped_rule "rc=$rc"; fi

# --- invalid bytes in the MIDDLE of a file, under a UTF-8 locale. --------------
# Catches: the fallback removed. sed aborts at the bad line in a UTF-8 locale; the
# later GREPQ line must still be judged on ITS OWN stripped text.
d=$(fx badbytes); printf 'set -o pipefail\necho ok\nprintf \xff\xfe x\necho ok\nproduce | grep -q x\n' > "$d/scripts/fixture.sh"
base=$( cd "$d" && LC_ALL=C bash "$SUBJECT" scripts 2>/dev/null ); baserc=$?
skipped=0; tried=0
for loc in en_US.UTF-8 C.UTF-8; do
  if ! real_loc=$(loc_name "$loc"); then printf '  skip  %-62s locale %s not installed\n' "invalid_bytes_middle_$loc" "$loc"; skipped=$((skipped+1)); continue; fi
  tried=$((tried+1))
  got=$( cd "$d" && LC_ALL=$real_loc bash "$SUBJECT" scripts 2>/dev/null ); grc=$?
  if (( grc == 1 )) && (( baserc == 1 )) && [[ "$got" == "$base" ]] && grep -qF 'fixture.sh:5 ' <<<"$got"; then pass "invalid_bytes_middle_$loc"; else fail "invalid_bytes_middle_$loc" "rc=$grc base=$baserc got=[$got] base=[$base]"; fi
done
(( tried > 0 )) || { printf '  skip  %-62s no UTF-8 locale installed: the fallback is not exercised here\n' invalid_bytes_middle_all_locales; skipped=$((skipped+1)); }

# --- speed guard: external processes do not scale with lines. -------------------
# Catches: a per-line fork coming back; the fallback decided once per RUN instead of per file.
# N, plain case: one valid 3,000-line file costs 1 sed (the pass) + 2 grep (set -e / pipefail probes) = 3; allow 4 in all.
wd=$(wrappers wrap_plain); cf="$work/count_plain"; : > "$cf"
d=$(fx speed_plain); { echo 'set -uo pipefail'; i=0; while (( i < 3000 )); do echo "echo \"line $i\" 'x'"; i=$((i+1)); done; } > "$d/scripts/fixture.sh"
out=$( cd "$d" && PATH="$wd:$PATH" HYG_COUNT="$cf" bash "$SUBJECT" scripts 2>&1 ); rc=$?
tot=$("$REAL_GREP" -c . "$cf" || true)
if (( rc == 0 )) && (( tot <= 4 )) && (( $(count_of "$cf" sed) <= 1 )); then pass "speed_3000_lines_total_${tot}_external_procs_le_4"; else fail speed_3000_lines_external_procs "rc=$rc total=$tot sed=$(count_of "$cf" sed)"; fi
# Two files: invalid bytes (5 non-comment lines) then valid 3,000 lines. Bound for sed:
# valid file 1 + invalid file (1 failed pass + 1 per NON-COMMENT line = 5) = 7. A per-run
# fallback would pay ~3,000 for the second file.
if two_loc=$(loc_name en_US.UTF-8 || loc_name C.UTF-8); then
  wd=$(wrappers wrap_two); cf="$work/count_two"; : > "$cf"
  d=$(fx speed_two); printf '# bad\nset -uo pipefail\necho a\nprintf \xff x\necho b\necho c\n' > "$d/scripts/a_bad.sh"
  cp "$work/speed_plain/scripts/fixture.sh" "$d/scripts/b_valid.sh"
  out=$( cd "$d" && LC_ALL=$two_loc PATH="$wd:$PATH" HYG_COUNT="$cf" bash "$SUBJECT" scripts 2>&1 ); rc=$?
  nsed=$(count_of "$cf" sed)
  if (( rc == 0 )) && (( nsed <= 7 )); then pass "fallback_is_per_file_sed_${nsed}_le_7"; else fail fallback_is_per_file "rc=$rc sed=$nsed (bound 7)"; fi
else
  printf '  skip  %-62s no UTF-8 locale installed\n' fallback_is_per_file; skipped=$((skipped+1))
fi

# --- R2: a sed that loses a line must not shift every later line. ---------------
# Catches: the desync guard removed (the later line would be judged on the NEXT line's text).
wd="$work/wrap_dropper"; mkdir -p "$wd"
printf '#!/bin/sh\n%s "$@" | %s 2d\n' "$REAL_SED" "$REAL_SED" > "$wd/sed"; chmod +x "$wd/sed"
d=$(fx desync); printf '%s\n' 'set -o pipefail' 'echo hi' 'produce | grep -q x' 'echo done' > "$d/scripts/fixture.sh"
out=$( cd "$d" && PATH="$wd:$PATH" bash "$SUBJECT" scripts 2>&1 ); rc=$?
if (( rc == 1 )) && grep -qF 'fixture.sh:3 ' <<<"$out" && (( $(grep -c GREPQ <<<"$out") == 1 )); then pass desync_guard_rescans_per_line; else fail desync_guard_rescans_per_line "rc=$rc: $out"; fi

# --- R1 / M9: no temp file -> still scan, say so once, never report clean. -----
# Catches: mktemp failure turned into "skip the file" (clean, rc 0), or into a bare exit.
d=$(fx notmp); printf '%s\n' 'set -o pipefail' 'produce | grep -q x' > "$d/scripts/fixture.sh"
out=$( cd "$d" && TMPDIR="/nonexistent-$$-$RANDOM" bash "$SUBJECT" scripts 2>&1 ); rc=$?
if (( rc == 1 )) && grep -qF 'fixture.sh:2 ' <<<"$out" && ! grep -qF 'clean' <<<"$out" && (( $(grep -c 'cannot create a temp file' <<<"$out") == 1 )); then
  pass no_temp_dir_still_scans_never_clean; else fail no_temp_dir_still_scans_never_clean "rc=$rc: $out"; fi
ro="$work/readonly"; rm -rf "$ro"; mkdir -p "$ro"; chmod 0555 "$ro"
if ( : > "$ro/probe" ) 2>/dev/null; then
  printf '  skip  %-62s directory is writable despite 0555 (running as root)\n' no_temp_readonly_dir; skipped=$((skipped+1)); rm -f "$ro/probe"
else
  out=$( cd "$d" && TMPDIR="$ro" bash "$SUBJECT" scripts 2>&1 ); rc=$?
  if (( rc == 1 )) && grep -qF 'fixture.sh:2 ' <<<"$out" && ! grep -qF 'clean' <<<"$out"; then pass no_temp_readonly_dir_still_scans; else fail no_temp_readonly_dir_still_scans "rc=$rc: $out"; fi
fi
chmod 0755 "$ro"

# --- temp-file cleanup on every way out. ----------------------------------------
# Catches: the per-file rm dropped (leak after normal end); the EXIT trap removed
# (leak when killed mid-scan or on the early exit).
tdir="$work/tmpd"; rm -rf "$tdir"; mkdir -p "$tdir"
# two files: a leak per file shows up even though the EXIT trap removes the last one.
d=$(fx cleanup_ok); printf '%s\n' 'set -uo pipefail' 'echo hi' > "$d/scripts/fixture.sh"; cp "$d/scripts/fixture.sh" "$d/scripts/second.sh"
( cd "$d" && TMPDIR="$tdir" bash "$SUBJECT" scripts >/dev/null 2>&1 )
if [[ -z "$(ls -A "$tdir")" ]]; then pass tmp_removed_after_normal_run; else fail tmp_removed_after_normal_run "left: $(ls "$tdir")"; fi
rm -rf "$tdir"; mkdir -p "$tdir"
d=$(fx cleanup_empty); rm -rf "$d/scripts"; mkdir -p "$d/scripts"
( cd "$d" && TMPDIR="$tdir" bash "$SUBJECT" scripts >/dev/null 2>&1 ); rc=$?
if (( rc == 2 )) && [[ -z "$(ls -A "$tdir")" ]]; then pass tmp_absent_after_early_exit_no_sources; else fail tmp_absent_after_early_exit_no_sources "rc=$rc left: $(ls "$tdir")"; fi

# signals: the gate must be PROVABLY mid-scan when the signal is sent. A fixed delay, a poll
# of "temp file exists and no child right now" and a big fixture are all races: bash swallows
# a SIGINT that arrives while a foreground child runs and that child was not itself signalled
# (rc 0, nothing left), and a starved poller can signal after the scan ended. So a `sed` is
# planted on PATH (the gate's one-pass strip, which runs once its temp file exists) that
# creates a marker and then BLOCKS for a minute: the gate is held inside a foreground child,
# temp file present. The case waits for
# the marker (never for a clock), signals the gate's whole process group (what a terminal's
# Ctrl-C does: the blocked child dies of it and bash exits at once), and asserts rc > 128 and
# an empty temp dir. No marker within the bound = INCONCLUSIVE = FAIL; a gate that exits 0
# after the signal is a FAIL too. The gate runs through perl, which makes it a process-group
# leader and restores SIGINT (a background job of a non-interactive shell ignores it).
sg="$work/sig_bin"; mkdir -p "$sg"
cat > "$sg/sed" <<GREPEOF
#!/bin/sh
for f in "\$TMPDIR"/*; do
  if [ -e "\$f" ]; then : > "\$TMPDIR/../sig-marker"; exec sleep 60; fi
done
exec "$REAL_SED" "\$@"
GREPEOF
chmod +x "$sg/sed"
d=$(fx cleanup_big); { echo 'set -uo pipefail'; i=0; while (( i < 40 )); do echo "echo \"l $i\" 'x'"; i=$((i+1)); done; echo 'A=1 true   # a candidate line: the one-pass prefilter reaches its sed only when one exists'; } > "$d/scripts/fixture.sh"
sigcase() { # name signal bash
  local name="$1" sig="$2" sh="$3" pid i rc left
  command -v perl >/dev/null 2>&1 || { printf '  skip  %-62s needs perl (process group, SIGINT default)\n' "$name"; skipped=$((skipped+1)); return; }
  rm -rf "$tdir"; mkdir -p "$tdir"; rm -f "$work/sig-marker"
  ( cd "$d" && PATH="$sg:$PATH" TMPDIR="$tdir" exec perl -e '$SIG{INT}="DEFAULT"; setpgrp(0,0); exec @ARGV' "$sh" "$SUBJECT" scripts >/dev/null 2>&1 ) & pid=$!
  i=0; while [[ ! -e "$work/sig-marker" ]] && kill -0 "$pid" 2>/dev/null && (( i < 400 )); do sleep 0.05; i=$((i+1)); done
  if [[ ! -e "$work/sig-marker" ]] || [[ -z "$(ls -A "$tdir")" ]]; then
    kill -KILL -- "-$pid" 2>/dev/null; wait "$pid" 2>/dev/null
    fail "$name" "inconclusive: the gate never reached the blocked scan (no marker, or no temp file)"; return
  fi
  kill -"$sig" -- "-$pid"; wait "$pid" 2>/dev/null; rc=$?
  kill -KILL -- "-$pid" 2>/dev/null
  left="$(ls -A "$tdir")"
  if (( rc > 128 )) && [[ -z "$left" ]]; then pass "$name"; else fail "$name" "rc=$rc (want >128: killed mid-scan) left: $left"; fi
}
shells=("$(command -v bash)"); [[ -x /bin/bash && "$(/bin/bash -c 'echo $BASH_VERSION')" != "$("${shells[0]}" -c 'echo $BASH_VERSION')" ]] && shells+=(/bin/bash)
for sh in "${shells[@]}"; do
  v=$("$sh" -c 'echo ${BASH_VERSINFO[0]}')
  sigcase "tmp_removed_on_TERM_mid_scan_bash$v" TERM "$sh"
  sigcase "tmp_removed_on_INT_mid_scan_bash$v" INT "$sh"
done

# ---------------------------------------------------------------------------
# Nested quotes, and the EXEMPTION marker. Every case is a function of the subject
# path, so a MUTANT of the gate can be run through the very same case: a case counts
# only if the unmutated copy (the control) is GREEN and the mutant is RED.
# provenance: derived -- from the 2026-12-08 review of the gate (a pipeline inside
# "$( ... )" was invisible; the gate had no way to record a legitimate exception).
# ---------------------------------------------------------------------------
echo "gate-hygiene-fitness selftest (nested quotes, exemptions, mutants)"

# gate_run SUBJECT BODY [ENV=VAL...] -- scan a one-file fixture; sets g_out g_rc.
gate_run() {
  local subj="$1" body="$2"; shift 2
  local d="$work/gr"; rm -rf "$d"; mkdir -p "$d/scripts"
  printf '%s\n' "$body" > "$d/scripts/fixture.sh"
  # The assignments are exported inside the substitution's own subshell: no external env, which would be an
  # undeclared tool of this suite.
  g_out=$( cd "$d" && { local a; for a in "$@"; do export "${a?}"; done; bash "$subj" scripts 2>&1; } ); g_rc=$?
}
nl=$'\n'
H='#!/usr/bin/env bash'${nl}'set -uo pipefail'
BN='bash -n "$m"'
# A reason of exactly 12 characters, and one of 11.
R12='twelve chars'; R11='eleven char'
n_count() { grep -c "$1" <<<"$g_out" || true; }

# each case: return 0 when the property holds, else echo why and return 1.
c_nested_flagged() { gate_run "$1" "$H${nl}OUT=\$(cat /dev/null)${nl}"'r="$(printf "%s" "$OUT" | grep -q a && echo no || echo yes)"'
  (( g_rc == 1 )) && grep -qF 'fixture.sh:4 ' <<<"$g_out" && grep -qF GREPQ-UNDER-PIPEFAIL <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_nested_clean_stays_clean() { gate_run "$1" "$H${nl}"'r="$(printf "%s" "$OUT")"'"${nl}"'grep -q a <<<"$r" && echo hit'"${nl}"'echo "a | grep -q b"'
  (( g_rc == 0 )) || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_exempt_same_line() { gate_run "$1" "$H${nl}$BN # hygiene-ok: BASH-N-AS-VALIDATION $R12"
  (( g_rc == 0 )) && grep -qE 'exempt .*fixture.sh:3' <<<"$g_out" && grep -qF '1 exemption(s)' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_exempt_line_above() { gate_run "$1" "$H${nl}# hygiene-ok: BASH-N-AS-VALIDATION $R12${nl}$BN"
  (( g_rc == 0 )) && grep -qF '1 exemption(s)' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_exempt_exactly_one_rule() { gate_run "$1" "$H${nl}"'pkill -x a; produce | grep -q x # hygiene-ok: PKILL-X-FALSE-SUCCESS '"$R12"
  (( g_rc == 1 )) && grep -qF 'fixture.sh:3  GREPQ-UNDER-PIPEFAIL' <<<"$g_out" && ! grep -qE '^  scripts/fixture.sh:3  PKILL' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_exempt_exactly_one_line() { gate_run "$1" "$H${nl}# hygiene-ok: BASH-N-AS-VALIDATION $R12${nl}$BN${nl}$BN"
  (( g_rc == 1 )) && grep -qF 'fixture.sh:5 ' <<<"$g_out" && ! grep -qF 'fixture.sh:4 ' <<<"$g_out" && grep -qF '1 exemption(s)' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_trailing_marker_not_next_line() { gate_run "$1" "$H${nl}$BN # hygiene-ok: BASH-N-AS-VALIDATION $R12${nl}$BN"
  (( g_rc == 1 )) && grep -qF 'fixture.sh:4 ' <<<"$g_out" && ! grep -qE '^  scripts/fixture.sh:3 ' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_no_reason_is_a_finding() { gate_run "$1" "$H${nl}$BN # hygiene-ok: BASH-N-AS-VALIDATION"
  (( g_rc == 1 )) && grep -qF HYGIENE-OK-INVALID <<<"$g_out" && grep -qF BASH-N-AS-VALIDATION <<<"$g_out" && grep -qF 'fixture.sh:3  BASH-N' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_short_reason_is_a_finding() { gate_run "$1" "$H${nl}$BN # hygiene-ok: BASH-N-AS-VALIDATION $R11"
  (( g_rc == 1 )) && grep -qF HYGIENE-OK-INVALID <<<"$g_out" && grep -qF 'fixture.sh:3  BASH-N' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_unknown_rule_is_a_finding() { gate_run "$1" "$H${nl}$BN # hygiene-ok: NO-SUCH-RULE $R12"
  (( g_rc == 1 )) && grep -qF HYGIENE-OK-INVALID <<<"$g_out" && grep -qF 'fixture.sh:3  BASH-N' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_other_rule_does_not_exempt() { gate_run "$1" "$H${nl}$BN # hygiene-ok: GREPQ-UNDER-PIPEFAIL $R12"
  (( g_rc == 1 )) && grep -qF 'fixture.sh:3  BASH-N' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_exemptions_listed_and_counted() { gate_run "$1" "$H${nl}$BN # hygiene-ok: BASH-N-AS-VALIDATION $R12${nl}# hygiene-ok: BASH-N-AS-VALIDATION second one ok${nl}$BN"
  (( g_rc == 0 )) && grep -qF '2 exemption(s)' <<<"$g_out" && (( $(grep -c '  exempt  ' <<<"$g_out") == 2 )) && grep -qF "$R12" <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_zero_exemptions_reported() { gate_run "$1" "$H${nl}echo hi"
  (( g_rc == 0 )) && grep -qF '0 exemption(s)' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_marker_in_a_string_is_no_marker() { gate_run "$1" "$H${nl}"'echo "x # hygiene-ok: BASH-N-AS-VALIDATION '"$R12"'"; '"$BN"
  (( g_rc == 1 )) && grep -qF 'fixture.sh:3  BASH-N' <<<"$g_out" && grep -qF '0 exemption(s)' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_exempt_in_line_by_line_mode() { gate_run "$1" "$H${nl}$BN # hygiene-ok: BASH-N-AS-VALIDATION $R12" TMPDIR=/nonexistent/none
  (( g_rc == 0 )) && grep -qF '1 exemption(s)' <<<"$g_out" && (( $(grep -c '  exempt  ' <<<"$g_out") == 1 )) || { echo "rc=$g_rc: $g_out"; return 1; }; }

c_prefilter_pkill() { gate_run "$1" "$H${nl}pkill -x a"
  (( g_rc == 1 )) && grep -qF 'fixture.sh:3  PKILL-X-FALSE-SUCCESS' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_prefilter_bare_grep() { gate_run "$1" "set -e${nl}grep a f"
  (( g_rc == 1 )) && grep -qF 'fixture.sh:2  BARE-GREP-UNDER-SET-E' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_prefilter_grepq() { gate_run "$1" "$H${nl}produce | grep -q x"
  (( g_rc == 1 )) && grep -qF 'fixture.sh:3  GREPQ-UNDER-PIPEFAIL' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_prefilter_bash_n() { gate_run "$1" "$H${nl}$BN"
  (( g_rc == 1 )) && grep -qF 'fixture.sh:3  BASH-N-AS-VALIDATION' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_prefilter_prefix_assign() { gate_run "$1" "$H${nl}"'FOO=1 cmd $FOO/x'
  (( g_rc == 1 )) && grep -qF 'fixture.sh:3  PREFIX-ASSIGN-EXPAND' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_prefix_assign_name_exact() { gate_run "$1" "$H${nl}"'cid=1 cmd $cidd/x'
  (( g_rc == 0 )) || { echo "rc=$g_rc: $g_out"; return 1; }
  gate_run "$1" "$H${nl}"'cid=1 cmd $cid/x'
  (( g_rc == 1 )) && grep -qF 'fixture.sh:3  PREFIX-ASSIGN-EXPAND' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_set_e_read_for_the_file() { gate_run "$1" "grep a f"
  (( g_rc == 0 )) || { echo "rc=$g_rc: $g_out"; return 1; }
  gate_run "$1" "set -e${nl}grep a f"
  (( g_rc == 1 )) && grep -qF BARE-GREP-UNDER-SET-E <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_marker_lapses_over_a_gap() { gate_run "$1" "$H${nl}# hygiene-ok: BASH-N-AS-VALIDATION $R12${nl}echo gap${nl}$BN"
  (( g_rc == 1 )) && grep -qF 'fixture.sh:5  BASH-N' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_findings_in_the_second_file() { local d="$work/gr2"; rm -rf "$d"; mkdir -p "$d/scripts"
  printf '%s\n' "$H" 'echo a' > "$d/scripts/a.sh"; printf '%s\n' "$H" 'pkill -x q' "$BN" > "$d/scripts/b.sh"
  g_out=$( cd "$d" && bash "$1" scripts 2>&1 ); g_rc=$?
  (( g_rc == 1 )) && grep -qF 'scripts/b.sh:3  PKILL' <<<"$g_out" && grep -qF 'scripts/b.sh:4  BASH-N' <<<"$g_out" && grep -qF '2 finding(s) across 2 shell file(s)' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }

c_marker_does_not_cross_files() { local d="$work/gr3"; mkdir -p "$d/scripts"
  printf '%s\n' "$H" "# hygiene-ok: BASH-N-AS-VALIDATION $R12" > "$d/scripts/a.sh"; printf '%s\n' 'echo x' 'echo y' 'echo z' "$BN" > "$d/scripts/b.sh"
  g_out=$( cd "$d" && bash "$1" scripts 2>&1 ); g_rc=$?
  (( g_rc == 1 )) && grep -qF 'scripts/b.sh:4  BASH-N' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }

# The scan must find candidates with ONLY portable grep options: `grep -Z` is --decompress on BSD grep and ugrep (the scan then saw 0
# candidates on macOS while a trial merge held 47 real hits). The rule's own fixture shape, `if ! printf x | grep -q y` under pipefail.
# Behaviour alone is host-dependent (GNU grep honours -Z, so the mutant behaves the same on Linux): the case also pins statically
# that no grep invocation in the gate carries a short-option cluster with Z.
c_null_separator_portable() { if grep -qE 'grep[[:space:]]+-[A-Za-z]*Z' "$1"; then echo "gate uses GNU-only grep -Z"; return 1; fi
  gate_run "$1" "set -o pipefail${nl}"'if ! printf x | grep -q y; then echo no; fi'
  (( g_rc == 1 )) && grep -qF 'fixture.sh:2  GREPQ-UNDER-PIPEFAIL' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }

new_cases="null_separator_portable marker_does_not_cross_files prefilter_pkill prefilter_bare_grep prefilter_grepq prefilter_bash_n prefilter_prefix_assign set_e_read_for_the_file marker_lapses_over_a_gap findings_in_the_second_file nested_flagged nested_clean_stays_clean exempt_same_line exempt_line_above exempt_exactly_one_rule exempt_exactly_one_line trailing_marker_not_next_line no_reason_is_a_finding short_reason_is_a_finding unknown_rule_is_a_finding other_rule_does_not_exempt exemptions_listed_and_counted zero_exemptions_reported marker_in_a_string_is_no_marker exempt_in_line_by_line_mode"
for c in $new_cases; do
  if why=$("c_$c" "$SUBJECT"); then pass "$c"; else fail "$c" "$(printf '%s' "$why" | head -3 | tr '\n' '|')"; fi
done

# A marker above a file with invalid bytes: the lockstep fallback rescans the file, and
# an exemption must be listed once, not once per pass.
if real_loc=$(loc_name C.UTF-8) || real_loc=$(loc_name en_US.UTF-8); then
  d=$(fx exempt_rescan); printf '%s\n' 'set -uo pipefail' > "$d/scripts/fixture.sh"; printf 'printf \xff\xfe x\n' >> "$d/scripts/fixture.sh"
  printf '%s\n' "$BN # hygiene-ok: BASH-N-AS-VALIDATION $R12" >> "$d/scripts/fixture.sh"
  out=$( cd "$d" && LC_ALL="$real_loc" bash "$SUBJECT" scripts 2>&1 ); rc=$?
  if (( rc == 0 )) && (( $(grep -c '  exempt  ' <<<"$out") == 1 )) && grep -qF '1 exemption(s)' <<<"$out"; then pass exempt_listed_once_across_rescan
  else fail exempt_listed_once_across_rescan "rc=$rc: $(tr '\n' '|' <<<"$out" | cut -c1-300)"; fi
else printf '  skip  %-62s no UTF-8 locale installed\n' exempt_listed_once_across_rescan; skipped=$((skipped+1)); fi

# --- the default scope is EVERY tracked *.sh, held to a ratchet (2026-12-21). ------------------------------------------------
# provenance: derived -- from the 2026-12-21 finding in the subject's header: the default scope was `scripts benchmarks`, 19 of
# the 20 master hits sat outside it, and a trial merge's 47 new hits in _shared/probes/ went unseen. Hashes are measured values
# (git hash-object of the fixture line), so these cases are pinning: true.
# rt_run BODY [RATCHET_ROW_MODE] -- a git fixture with ONE hit in _shared/probes/ (outside the old default), run with NO path.
#   mode: none | row | stale | shifted. Sets g_out g_rc.
rt_hit='produce | grep -q x && echo found'
rt_run() {
  local subj="$1" mode="$2" d="$work/rt" h
  rm -rf "$d"; mkdir -p "$d/_shared/probes" "$d/benchmarks"
  printf '%s\n' '#!/usr/bin/env bash' 'set -o pipefail' "$rt_hit" > "$d/_shared/probes/x.sh"
  h=$(printf '%s\n' "$rt_hit" | git hash-object --stdin | cut -c1-12)
  case "$mode" in
    row) printf '_shared/probes/x.sh\tGREPQ-UNDER-PIPEFAIL\t%s\tpre-existing, owner approval needed to fix\n' "$h" > "$d/benchmarks/gate-hygiene-ratchet.tsv";;
    stale) printf '%s\n' '#!/usr/bin/env bash' 'set -o pipefail' 'echo fixed' > "$d/_shared/probes/x.sh"
      printf '_shared/probes/x.sh\tGREPQ-UNDER-PIPEFAIL\t%s\tpre-existing, owner approval needed to fix\n' "000000000000" > "$d/benchmarks/gate-hygiene-ratchet.tsv";;
    shifted) printf '_shared/probes/x.sh\tGREPQ-UNDER-PIPEFAIL\t%s\tpre-existing, owner approval needed to fix\n' "$h" > "$d/benchmarks/gate-hygiene-ratchet.tsv"
      printf '%s\n' '#!/usr/bin/env bash' '# a' '# b' '# c' 'set -o pipefail' "$rt_hit" > "$d/_shared/probes/x.sh";;
  esac
  ( cd "$d" && git init -q && git add -A ) >/dev/null 2>&1
  g_out=$( cd "$d" && bash "$subj" 2>&1 ); g_rc=$?
}
c_new_hit_outside_old_scope_fails() { rt_run "$1" none
  (( g_rc == 1 )) && grep -qF '_shared/probes/x.sh:3  GREPQ-UNDER-PIPEFAIL' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_ratcheted_hit_passes() { rt_run "$1" row
  (( g_rc == 0 )) && grep -qF '1 pre-existing finding(s)' <<<"$g_out" && grep -qF 'clean' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_stale_ratchet_row_fails() { rt_run "$1" stale
  (( g_rc == 1 )) && grep -qF 'stale ratchet row' <<<"$g_out" && grep -qF 'GREPQ-UNDER-PIPEFAIL' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_ratchet_survives_line_shift() { rt_run "$1" shifted
  (( g_rc == 0 )) && grep -qF '_shared/probes/x.sh' <<<"$g_out" || (( g_rc == 0 )) || { echo "rc=$g_rc: $g_out"; return 1; }; }
c_explicit_scan_ignores_ratchet() { rt_run "$1" row
  g_out=$( cd "$work/rt" && bash "$1" _shared/probes 2>&1 ); g_rc=$?
  (( g_rc == 1 )) && grep -qF 'x.sh:3  GREPQ-UNDER-PIPEFAIL' <<<"$g_out" || { echo "rc=$g_rc: $g_out"; return 1; }; }
for c in new_hit_outside_old_scope_fails ratcheted_hit_passes stale_ratchet_row_fails ratchet_survives_line_shift explicit_scan_ignores_ratchet; do
  if why=$("c_$c" "$SUBJECT"); then pass "$c"; else fail "$c" "$(printf '%s' "$why" | head -3 | tr '\n' '|')"; fi
done

# --- mutants of the gate. expect_red CASE NAME OLD NEW: the control copy must pass the
# case, the mutant (OLD replaced by NEW, verified to differ) must fail it. -------------
mutdir="$work/mut"; mkdir -p "$mutdir"
subj_text="$(cat "$SUBJECT")"
expect_red() {
  local cs="$1" name="$2" old="$3" new="$4" ctl="$mutdir/ctl-$2.sh" mut="$mutdir/mut-$2.sh" mt
  printf '%s\n' "$subj_text" > "$ctl"
  # a literal first-occurrence replace without ${//} quoting (bash 3.2 keeps the quotes of a quoted replacement)
  if [[ "$subj_text" != *"$old"* ]]; then fail "mutant_$name" "the patch target is not in the gate (vacuous mutant)"; return; fi
  mt="${subj_text%%"$old"*}${new}${subj_text#*"$old"}"
  if [[ "$mt" == "$subj_text" ]]; then fail "mutant_$name" "the patch did not change the gate (vacuous mutant)"; return; fi
  printf '%s\n' "$mt" > "$mut"
  if ! "c_$cs" "$ctl" >/dev/null; then fail "mutant_$name" "control (unmutated copy) is not green for $cs"; return; fi
  _ok0=$ok
  if "c_$cs" "$mut" >/dev/null; then fail "mutant_$name" "mutant survived: $cs still passes"; else pass "mutant_${name}_RED_with_green_control"; fi
  if (( ok > _ok0 )); then echo "MUTATION-RED: $name"; fi
}
expect_red nested_flagged nested_prefix_removed 's/\"\$(/ \$(/g; s/)\"/) /g; ' ''
expect_red exempt_same_line exempt_check_removed '[[ "$ex_here" == *" $3 "* ]] && return' ':'
expect_red exempt_exactly_one_rule exempt_any_rule '[[ "$ex_here" == *" $3 "* ]] && return' '[[ -n "$ex_here" ]] && return'
expect_red no_reason_is_a_finding reason_not_required '(( ${#m_reason} < 12 ))' '(( ${#m_reason} < 0 ))'
expect_red short_reason_is_a_finding reason_threshold_off_by_one '(( ${#m_reason} < 12 ))' '(( ${#m_reason} < 11 ))'
expect_red unknown_rule_is_a_finding unknown_rule_accepted '[[ -z "$m_id" || "$KNOWN_RULES" != *" $m_id "* ]]' '[[ -z "$m_id" ]]'
expect_red exemptions_listed_and_counted not_listed 'list_exempt "$f" "$n" "$m_id" "$m_reason"' ':'
expect_red exemptions_listed_and_counted count_missing_clean_line '0 findings, %d exemption(s).\n'"'"' "${#files[@]}" "$exempts"' '0 findings, %d exemption(s).\n'"'"' "${#files[@]}" 0'
expect_red exempt_exactly_one_line count_missing_failing_line '"$findings" "${#files[@]}" "$exempts"' '"$findings" "${#files[@]}" 0'
expect_red exempt_line_above above_marker_ignored 'ex_here="$ex_next"; ex_next=""' 'ex_here=""; ex_next=""'
expect_red exempt_exactly_one_line above_marker_sticks 'ex_here="$ex_next"; ex_next=""' 'ex_here="$ex_next"'
expect_red trailing_marker_not_next_line trailing_marker_leaks 'else ex_here="${ex_here:- }${m_id} "; fi' 'else ex_here="${ex_here:- }${m_id} "; ex_next="$ex_here"; fi'
expect_red marker_in_a_string_is_no_marker quote_balance_removed '&& q="${pre//[^\"]/}" && (( ${#q} % 2 == 0 ))' ''
expect_red exempt_in_line_by_line_mode per_line_list_dropped 'printf '"'"'  exempt  %s:%s  %-22s %s\n'"'"' "$1" "$2" "$3" "$4"; exempts=$((exempts+1))' ':'
expect_red prefilter_pkill prefilter_pkill_dropped "cand_re='pkill|" "cand_re='"
expect_red prefilter_bare_grep prefilter_grep_dropped 'pkill|grep|' 'pkill|'
expect_red prefilter_bash_n prefilter_bash_n_dropped 'bash[[:space:]]+-n|hygiene-ok:|' 'hygiene-ok:|'
expect_red exempt_line_above prefilter_marker_dropped 'hygiene-ok:|^[[:space:]]*[A-Za-z_]' '^[[:space:]]*[A-Za-z_]'
expect_red prefilter_prefix_assign prefilter_assign_dropped "hygiene-ok:|^[[:space:]]*[A-Za-z_][A-Za-z_0-9]*=[^[:space:];&|]+[[:space:]]'" "hygiene-ok:'"
expect_red set_e_read_for_the_file set_e_never_read "grep -lE '^[[:space:]]*set[[:space:]]+-[a-z]*e'" "grep -lE '^[[:space:]]*set[[:space:]]+-[a-z]*e_never'"
expect_red prefilter_grepq pipefail_never_read "grep -lE '^[[:space:]]*set[[:space:]].*pipefail'" "grep -lE '^[[:space:]]*set[[:space:]].*pipefail_never'"
expect_red null_separator_portable gnu_only_grep_Z_separator 'grep -aHn --null -E' 'grep -aHnZ -E'
expect_red marker_lapses_over_a_gap exemption_outlives_its_line '"$n" != "$((prev_n + 1))" ]]; then ex_next=""; fi' '"$n" != "$((prev_n + 1))" ]]; then :; fi'
expect_red marker_does_not_cross_files file_boundary_ignored '[[ "$f" != "$prev_f" || ' '[[ '
expect_red nested_clean_stays_clean strip_ignored_on_candidates 'printf '"'"'%s\n'"'"' ${c_txt[@]+"${c_txt[@]}"} | sed "$strip_sed"' 'printf '"'"'%s\n'"'"' ${c_txt[@]+"${c_txt[@]}"} | cat'
# the old default scope restored (scripts + benchmarks only): the outside-scope hit disappears, the case goes RED
expect_red new_hit_outside_old_scope_fails old_default_scope_restored "done < <(git ls-files '*.sh' 2>/dev/null | sort)" "done < <(find scripts benchmarks -type f -name '*.sh' 2>/dev/null | sort)"
# every finding treated as ratcheted: the new hit passes
expect_red new_hit_outside_old_scope_fails ratchet_takes_everything '[[ "$RATCHET" == *$'"'"'\n'"'"'"$key"$'"'"'\n'"'"'* ]] || return 1' ':'
# the ratchet never consulted: the held hit fails
expect_red ratcheted_hit_passes ratchet_never_consulted 'if ratchet_take "$1" "$3" "$line"; then' 'if false; then'
# stale rows ignored: the list could grow stale forever
expect_red stale_ratchet_row_fails stale_rows_ignored 'if (( stale || ratchet_bad )); then' 'if (( 0 )); then'
# a line NUMBER in the key instead of the content: a shift churns the ratchet
expect_red ratchet_survives_line_shift key_is_line_number 'key="$1"$'"'"'\t'"'"'"$2"$'"'"'\t'"'"'"$(line_hash "$3")"' 'key="$1"$'"'"'\t'"'"'"$2"$'"'"'\t'"'"'"$(line_hash "$n")"'
# the ratchet applied to an explicit scan too
expect_red explicit_scan_ignores_ratchet explicit_scan_loads_ratchet 'if (( default_scope )) && [[ -r "$ratchet_file" ]]; then' 'if [[ -r "$ratchet_file" ]]; then'
# the name matched as a substring again: `$cidd` is reported as a use of `cid`
expect_red prefix_assign_name_exact prefix_assign_substring_match '[[ "$rest" =~ $ref_re || ' '[[ "$rest" == *"\$$var"* || '
(( skipped == 0 )) || echo "  note: $skipped case(s) skipped explicitly above"

echo "$ok ok, $failed failed"
(( failed == 0 )) || exit 1
