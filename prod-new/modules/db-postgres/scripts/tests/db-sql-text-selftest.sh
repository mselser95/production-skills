#!/usr/bin/env bash
# db-sql-text-selftest.sh - hermetic selftest of the module's two TEXT checks: db-migration-lint.sh
# (DDL lint) and db-conf-check.sh (auto_explain preload + parameter-value rules). No Docker, no network.
# For every rule: a RED case (the bad fixture is refused, naming the rule), a GREEN case (the good fixture
# passes) and a MUTATION of the checker on a scratch copy that makes the red case go green. Every mutation
# is asserted applied (the patch changed the file exactly once) and PAIRED with a control: the unmutated
# scratch copy must still be red, else the case is `FAIL ... its control is not red`.
# Final line: `N ok, M failed`. Exit 1 if any failed.
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"
lint="$here/../db-migration-lint.sh"
conf="$here/../db-conf-check.sh"
fx="$here/ddl-lint-fixtures"
realconf="$here/../../db/conf"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { echo "ok   $1"; ok=$((ok + 1)); }
flunk() { echo "FAIL $1${2:+ ($2)}"; bad=$((bad + 1)); }

# run SCRIPT ARGS... -> $out, $rc
run() { out="$(bash "$@" 2>&1)"; rc=$?; }
# red NAME WANT-SUBSTRING SCRIPT ARGS...: exit 1 and the output names WANT
red() {
  local name="$1" want="$2"; shift 2
  run "$@"
  if [[ $rc == 1 && $out == *"$want"* ]]; then pass "$name"; else flunk "$name" "rc=$rc want exit 1 with '$want': ${out:0:160}"; fi
}
green() {
  local name="$1"; shift
  run "$@"
  if [[ $rc == 0 ]]; then pass "$name"; else flunk "$name" "rc=$rc: ${out:0:160}"; fi
}
# patch SRC DST OLD NEW: literal, OLD must occur exactly once; prints nothing, returns 1 when it did not apply
patch() {
  python3 -B -I - "$1" "$2" "$3" "$4" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
if s.count(sys.argv[3]) != 1:
    sys.exit(1)
t = s.replace(sys.argv[3], sys.argv[4])
if t == s:
    sys.exit(1)
open(sys.argv[2], "w", encoding="utf-8").write(t)
PY
}
n=0
# mutant NAME SCRIPT OLD NEW WANT-RULE-OR-SUBSTRING EXPECT-GREEN-WITH...: scratch copy with the patch must be GREEN on
# the red case (args after `--`), and the unmutated scratch copy must be RED on it
mutant() {
  local name="$1" script="$2" old="$3" new="$4" want="$5"; shift 5
  n=$((n + 1)); local ctl="$tmp/ctl$n.sh" mut="$tmp/mut$n.sh"
  cp "$script" "$ctl"
  if ! patch "$script" "$mut" "$old" "$new"; then flunk "mutant $name" "the patch did not apply exactly once: the case would be vacuous"; return; fi
  if cmp -s "$script" "$mut"; then flunk "mutant $name" "the mutation changed nothing"; return; fi
  run "$ctl" "$@"
  if [[ $rc != 1 || $out != *"$want"* ]]; then flunk "mutant $name" "its control is not red: rc=$rc ${out:0:120}"; return; fi
  run "$mut" "$@"
  if [[ $rc == 0 ]]; then pass "mutant $name: the red case goes green"; else flunk "mutant $name" "survived: rc=$rc ${out:0:120}"; fi
}

# imutant NAME SCRIPT OLD NEW FILE: the inverse: FILE is GREEN on the unmutated copy (control) and RED on the mutant
imutant() {
  local name="$1" script="$2" old="$3" new="$4"; shift 4
  n=$((n + 1)); local ctl="$tmp/ctl$n.sh" mut="$tmp/mut$n.sh"
  cp "$script" "$ctl"
  if ! patch "$script" "$mut" "$old" "$new"; then flunk "mutant $name" "the patch did not apply exactly once: the case would be vacuous"; return; fi
  run "$ctl" "$@"
  if [[ $rc != 0 ]]; then flunk "mutant $name" "its control is not green: rc=$rc ${out:0:120}"; return; fi
  run "$mut" "$@"
  if [[ $rc == 1 ]]; then pass "mutant $name: the green case goes red"; else flunk "mutant $name" "survived: rc=$rc ${out:0:120}"; fi
}

# ---- the DDL lint: one red case per rule, one good file, and the empty-directory rules
rules=(INDEX-NOT-CONCURRENTLY:index_not_concurrently CONCURRENTLY-IN-TRANSACTION:concurrently_in_transaction
  ADD-COLUMN-NOT-NULL-NO-DEFAULT:add_column_not_null_no_default CONSTRAINT-NOT-VALID:constraint_not_valid
  ALTER-COLUMN-TYPE:alter_column_type NO-LOCK-TIMEOUT:no_lock_timeout DROP-WITHOUT-ACK:drop_without_ack
  ADD-UNIQUE-PK-BUILDS-INDEX:add_unique_builds_index SET-NOT-NULL-SCANS:set_not_null_scans
  NO-REASON:suppression_without_reason UNKNOWN-RULE:suppression_unknown_rule)
for pair in "${rules[@]}"; do
  rule="${pair%%:*}"; file="$fx/bad/${pair#*:}.sql"
  red "lint: $rule is refused" "FAIL $rule " "$lint" "$file"
  # exactly that rule: no other rule fires on its fixture (a fixture that trips two proves neither)
  nf="$(grep -c '^FAIL ' <<<"$out")"
  [[ $nf == 1 || $rule == NO-REASON ]] && pass "lint: the $rule fixture trips only $rule" || flunk "lint: the $rule fixture trips only $rule" "$nf findings"
done
green "lint: the good migration (every safe form, with decoys in comments and strings) is clean" "$lint" "$fx/good/0001_all_good.sql"
green "lint: comments and string literals that mention dangerous SQL are not statements" "$lint" "$fx/good/decoys_in_comments_and_strings.sql"
red "lint: a lock_timeout only in a comment or string does not satisfy NO-LOCK-TIMEOUT" "FAIL NO-LOCK-TIMEOUT " "$lint" "$fx/bad/lock_timeout_only_in_a_comment.sql"
green "lint: a suppression with a reason silences exactly its statement" "$lint" "$fx/good/0001_all_good.sql"
mkdir -p "$tmp/empty"
red "lint: an empty directory is a FAILURE, not a pass" "FAIL EMPTY" "$lint" "$tmp/empty"
red "lint: a missing directory is a FAILURE, not a pass" "FAIL EMPTY" "$lint" "$tmp/does-not-exist"
run "$lint" --allow-empty "$tmp/empty"
[[ $rc == 0 && $out == *"scanned 0 files"* ]] && pass "lint: --allow-empty passes an empty directory AND says it scanned 0 files" || flunk "lint: --allow-empty on an empty directory" "rc=$rc $out"
run "$lint" --allow-empty "$fx/bad"
[[ $rc == 1 ]] && pass "lint: --allow-empty does not excuse findings in files that exist" || flunk "lint: --allow-empty with findings" "rc=$rc"
run "$lint"
[[ $rc == 2 ]] && pass "lint: no argument is a usage error (exit 2)" || flunk "lint: no argument" "rc=$rc"
mkdir -p "$tmp/nosql"; printf 'x' > "$tmp/nosql/notes.txt"
red "lint: a directory with no .sql file is empty, whatever else is in it" "FAIL EMPTY" "$lint" "$tmp/nosql"
# the module's own gate: it ships no migrations dir; the flag is the declared reason
green "lint: the module's own tree (db/migrations absent) passes with --allow-empty" "$lint" --allow-empty "$here/../../db/migrations"

# ---- mutations of the lint (each: red case -> green)
flagline='            if not allowed(rule, idx):'
for pair in "${rules[@]}"; do
  rule="${pair%%:*}"; file="$fx/bad/${pair#*:}.sql"
  case "$rule" in
    NO-LOCK-TIMEOUT) mutant "$rule check disabled" "$lint" '    if pending_lock and not allowed_anywhere("NO-LOCK-TIMEOUT"):' '    if False:' "FAIL $rule " "$file" ;;
    NO-REASON) mutant "$rule check disabled" "$lint" '        elif not reason:' '        elif False:' "FAIL $rule " "$file" ;;
    UNKNOWN-RULE) mutant "$rule check disabled" "$lint" '        if rule not in RULES:' '        if False:' "FAIL $rule " "$file" ;;
    *) mutant "$rule flag disabled" "$lint" "$flagline" "            if rule != \"$rule\" and not allowed(rule, first, last):" "FAIL $rule " "$file" ;;
  esac
done
red "lint: a comment before a statement does not hide it" "FAIL INDEX-NOT-CONCURRENTLY " "$lint" "$fx/bad/comment_before_statement.sql"
mutant "comment stripping removed (a leading comment now swallows the statement)" "$lint" '        if c == "-" and raw.startswith("--", i):' '        if False:' "FAIL INDEX-NOT-CONCURRENTLY " "$fx/bad/comment_before_statement.sql"
mutant "the suppression needs no reason" "$lint" '        elif not reason:' '        elif False:' "FAIL DROP-WITHOUT-ACK " "$fx/bad/suppression_without_reason.sql"
mutant "the zero-file failure removed" "$lint" '    print("FAIL EMPTY: scanned 0 files' '    sys.exit(0); print("FAIL EMPTY: scanned 0 files' "FAIL EMPTY" "$tmp/empty"
# a mutant of the decoy case runs the other way: GREEN file turns RED when the checker stops understanding strings/comments
n=$((n + 1)); cp "$lint" "$tmp/ctl$n.sh"
run "$tmp/ctl$n.sh" "$fx/good/decoys_in_comments_and_strings.sql"
ctl_rc=$rc
if patch "$lint" "$tmp/mut$n.sh" '        if c == "'"'"'":' '        if False:'; then
  run "$tmp/mut$n.sh" "$fx/good/decoys_in_comments_and_strings.sql"
  [[ $ctl_rc == 0 && $rc == 1 ]] && pass "mutant string-literal blanking removed: the decoy file goes red (control green)" || flunk "mutant string-literal blanking removed" "control rc=$ctl_rc, mutant rc=$rc"
else flunk "mutant string-literal blanking removed" "the patch did not apply exactly once"; fi

# ---- the second round: false negatives and false positives
red "lint: CREATE TABLE IF NOT EXISTS counts as an existing table" "FAIL INDEX-NOT-CONCURRENTLY " "$lint" "$fx/bad/create_table_if_not_exists_then_index.sql"
red "lint: an E'...\\'...' literal does not hide the next statement" "FAIL INDEX-NOT-CONCURRENTLY " "$lint" "$fx/bad/escape_string_hides_statement.sql"
red "lint: a suppression at the end of a line does not leak to the next statement" "FAIL DROP-WITHOUT-ACK " "$lint" "$fx/bad/suppression_leaks_to_next_statement.sql"
red "lint: SET lock_timeout = 0 does not satisfy NO-LOCK-TIMEOUT" "FAIL NO-LOCK-TIMEOUT " "$lint" "$fx/bad/lock_timeout_zero.sql"
red "lint: a DROP in the up section of a goose file is flagged" "FAIL DROP-WITHOUT-ACK " "$lint" "$fx/bad/drop_in_up_section_of_goose.sql"
green "lint: a goose Down section's DROP, NOT NULL / UNIQUE / SET NOT NULL on a table made in the same file: clean" "$lint" "$fx/good/goose_down_section.sql"
green "lint: the safe forms (USING INDEX, suppressions on their own statement, nested comment, E-string) are clean" "$lint" "$fx/good/safe_forms_for_new_rules.sql"
mutant "IF NOT EXISTS tables counted as new" "$lint" '            if not m.group(1):   # IF NOT EXISTS' '            if True:   # IF NOT EXISTS' "FAIL INDEX-NOT-CONCURRENTLY " "$fx/bad/create_table_if_not_exists_then_index.sql"
mutant "E-string backslash escapes ignored" "$lint" 'esc = i > 0 and raw[i - 1] in "eE"' 'esc = False and raw[i - 1] in "eE"' "FAIL INDEX-NOT-CONCURRENTLY " "$fx/bad/escape_string_hides_statement.sql"
mutant "a suppression also covers the following statement" "$lint" 'return any(r == rule and t == idx for _, r, t in allows)' 'return any(r == rule and t in (idx, idx - 1) for _, r, t in allows)' "FAIL DROP-WITHOUT-ACK " "$fx/bad/suppression_leaks_to_next_statement.sql"
mutant "lock_timeout = 0 accepted" "$lint" 'lock_set = not LOCK_OFF.match(text)' 'lock_set = True' "FAIL NO-LOCK-TIMEOUT " "$fx/bad/lock_timeout_zero.sql"
imutant "the goose Down marker not recognised" "$lint" 'if DOWN.search(ctext) and down_line is None:' 'if False:' "$fx/good/goose_down_section.sql"
imutant "NOT NULL flagged on a table made in the same file" "$lint" 'if not on_new and re.match(r"ADD\s+(COLUMN' 'if re.match(r"ADD\s+(COLUMN' "$fx/good/goose_down_section.sql"
imutant "block comments do not nest" "$lint" '                if raw.startswith("/*", j):' '                if False:' "$fx/good/safe_forms_for_new_rules.sql"

# ---- the configuration check
green "conf: the real conf files pass" "$conf" "$realconf"
confcopy() { # NAME: a fresh copy of the two conf files in $tmp/c/NAME
  mkdir -p "$tmp/c/$1"; cp "$realconf/postgresql.conf" "$realconf/postgresql.timescale.conf" "$tmp/c/$1/"
}
cmut() { # NAME FILE OLD NEW WANT: a data mutation of one conf file must be RED naming WANT
  local name="$1" file="$2" old="$3" new="$4" want="$5"
  confcopy "$name"
  if ! patch "$realconf/$file" "$tmp/c/$name/$file" "$old" "$new"; then flunk "conf: $name" "the patch did not apply exactly once"; return; fi
  red "conf: $name" "$want" "$conf" "$tmp/c/$name"
}
cmut "auto_explain removed from the Timescale list only" postgresql.timescale.conf "'timescaledb,pg_stat_statements,auto_explain'" "'timescaledb,pg_stat_statements'" "FAIL PRELOAD-TIMESCALE"
cmut "auto_explain removed from the base list only" postgresql.conf "'pg_stat_statements,auto_explain'" "'pg_stat_statements'" "FAIL PRELOAD-BASE"
cmut "timescaledb not first" postgresql.timescale.conf "'timescaledb,pg_stat_statements,auto_explain'" "'pg_stat_statements,timescaledb,auto_explain'" "must be FIRST"
cmut "the Timescale list moved into a comment" postgresql.timescale.conf "shared_preload_libraries = 'timescaledb,pg_stat_statements,auto_explain'" "# shared_preload_libraries = 'timescaledb,pg_stat_statements,auto_explain'" "FAIL PRELOAD-TIMESCALE"
cmut "the base list moved into a comment" postgresql.conf "shared_preload_libraries = 'pg_stat_statements,auto_explain'" "# shared_preload_libraries = 'pg_stat_statements,auto_explain'" "FAIL PRELOAD-BASE"
cmut "auto_explain.log_parameter_max_length line deleted" postgresql.conf "auto_explain.log_parameter_max_length = 0" "" "FAIL AE-PARAM-LENGTH"
cmut "auto_explain.log_parameter_max_length set to -1" postgresql.conf "auto_explain.log_parameter_max_length = 0" "auto_explain.log_parameter_max_length = -1" "FAIL AE-PARAM-LENGTH"
cmut "auto_explain.log_analyze on" postgresql.conf "auto_explain.log_analyze = off" "auto_explain.log_analyze = on" "FAIL AE-ANALYZE"
cmut "auto_explain on by default (threshold set)" postgresql.conf "auto_explain.log_min_duration = -1" "auto_explain.log_min_duration = '250ms'" "FAIL AE-DEFAULT-OFF"
cmut "the Timescale file turns auto_explain on" postgresql.timescale.conf "timescaledb.telemetry_level = off" "auto_explain.log_min_duration = 0" "FAIL AE-DEFAULT-OFF"
cmut "the Timescale file overrides the parameter length" postgresql.timescale.conf "timescaledb.telemetry_level = off" "auto_explain.log_parameter_max_length = -1" "FAIL AE-PARAM-LENGTH"
# a decoy that must stay green: the base file mentions the setting in a comment above the real line
confcopy decoy; printf '%s\n' "# shared_preload_libraries = 'auto_explain'" >> "$tmp/c/decoy/postgresql.conf"
green "conf: a decoy comment beside the real lines does not change the verdict" "$conf" "$tmp/c/decoy"
# a trailing comment after the value must not change the verdict (the inverse mutant below: unstripped, it goes red)
confcopy trailing; patch "$realconf/postgresql.conf" "$tmp/c/trailing/postgresql.conf" "shared_preload_libraries = 'pg_stat_statements,auto_explain'" "shared_preload_libraries = 'pg_stat_statements,auto_explain'   # note"
green "conf: a trailing comment after the value is ignored" "$conf" "$tmp/c/trailing"
n=$((n + 1)); cp "$conf" "$tmp/ctl$n.sh"
if patch "$conf" "$tmp/mut$n.sh" '        if ch == "#" and not q:' '        if False:'; then
  run "$tmp/mut$n.sh" "$tmp/c/trailing"
  [[ $rc == 1 ]] && pass "mutant conf checker: comments not stripped: the trailing-comment file goes red (control green)" || flunk "mutant conf checker: comments not stripped" "survived rc=$rc"
else flunk "mutant conf checker: comments not stripped" "the patch did not apply exactly once"; fi
# the checker's own mutations: the red case goes green
cred="$tmp/c/auto_explain removed from the Timescale list only"
mutant "conf checker: the Timescale list check removed" "$conf" '    if need not in t:' '    if False:' "FAIL PRELOAD-TIMESCALE" "$cred"
mutant "conf checker: the parameter-length rule removed" "$conf" 'if kv.get("auto_explain.log_parameter_max_length") != "0":' 'if False:' "FAIL AE-PARAM-LENGTH" "$tmp/c/auto_explain.log_parameter_max_length line deleted"
mutant "conf checker: the base list check removed" "$conf" '    if need not in b:' '    if False:' "FAIL PRELOAD-BASE" "$tmp/c/auto_explain removed from the base list only"
mutant "conf checker: the ANALYZE rule removed" "$conf" 'if kv.get("auto_explain.log_analyze") != "off":' 'if False:' "FAIL AE-ANALYZE" "$tmp/c/auto_explain.log_analyze on"
mutant "conf checker: the default-off rule removed" "$conf" 'if kv.get("auto_explain.log_min_duration") != "-1":' 'if False:' "FAIL AE-DEFAULT-OFF" "$tmp/c/auto_explain on by default (threshold set)"
mutant "conf checker: the FIRST-position rule removed" "$conf" 'if t and t[0] != "timescaledb":' 'if False:' "must be FIRST" "$tmp/c/timescaledb not first"
run "$conf" "$tmp/does-not-exist"
[[ $rc == 2 ]] && pass "conf: an unreadable directory is exit 2 (nothing checked), not a pass" || flunk "conf: unreadable directory" "rc=$rc"

echo "$ok ok, $bad failed"
[[ $bad == 0 ]]
