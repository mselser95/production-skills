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
# SELFTEST_COUNT_ONLY=1: a DRY run. Every case reports exactly once through pass/flunk, which then only COUNT (N) and print nothing; run() executes
# nothing. It prints `would run: N ok` and exits 0. The last case compares that count with this run's (ok + bad): a case that reports twice, or
# not at all, or only on one path, turns it red.
CNT="${SELFTEST_COUNT_ONLY:-}"; N=0
pass() { N=$((N + 1)); [[ -z $CNT ]] || return 0; echo "ok   $1"; ok=$((ok + 1)); }
flunk() { N=$((N + 1)); [[ -z $CNT ]] || return 0; echo "FAIL $1${2:+ ($2)}"; bad=$((bad + 1)); }

# run SCRIPT ARGS... -> $out, $rc
run() { if [[ -n $CNT ]]; then out=""; rc=0; return 0; fi; out="$(bash "$@" 2>&1)"; rc=$?; }
# broken: the MUTATED script is not a working script (a Python SyntaxError prints no Traceback): any `Traceback` or `Error` in its output, or an exit
# other than 0/1 (2 only on a row that sets M2=1 because it expects the self-error). Such a mutant is a HARNESS FAILURE, never a kill.
broken() { [[ $out == *Traceback* || $out == *Error* ]] && return 0; [[ $rc == 0 || $rc == 1 || ( ${M2:-} == 1 && $rc == 2 ) ]] && return 1; return 0; }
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
  # SELFTEST_COUNT_ONLY (dry run): run() executes nothing, so the mutated file would never be read: skip the python launch per case (p654)
  [[ -z ${CNT:-} ]] || return 0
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
  if broken; then flunk "mutant $name" "HARNESS: the mutated script is broken (rc=$rc): ${out:0:100}"; return; fi
  if [[ $rc == 0 ]]; then pass "mutant $name: the red case goes green"; else flunk "mutant $name" "survived: rc=$rc ${out:0:120}"; fi
  [[ $rc == 0 ]] && echo "MUTATION-RED: $name"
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
  if broken; then flunk "mutant $name" "HARNESS: the mutated script is broken (rc=$rc): ${out:0:100}"; return; fi
  if [[ $rc == 1 && $out == *"FAIL "* ]]; then pass "mutant $name: the green case goes red"; else flunk "mutant $name" "survived: rc=$rc ${out:0:120}"; fi
  [[ $rc == 1 && $out == *"FAIL "* ]] && echo "MUTATION-RED: $name"
}

# smutant NAME SCRIPT OLD NEW WANT FILE...: for a mutation the detector FAILS CLOSED on (exit 2, or another rule's finding): the control carries WANT,
# the mutant must LOSE it (the verdict changed) and must not crash (no Traceback)
smutant() {
  local name="$1" script="$2" old="$3" new="$4" want="$5"; shift 5
  n=$((n + 1)); local ctl="$tmp/ctl$n.sh" mut="$tmp/mut$n.sh"
  cp "$script" "$ctl"
  if ! patch "$script" "$mut" "$old" "$new"; then flunk "mutant $name" "the patch did not apply exactly once: the case would be vacuous"; return; fi
  run "$ctl" "$@"
  if [[ $rc != 1 || $out != *"$want"* ]]; then flunk "mutant $name" "its control is not red: rc=$rc ${out:0:120}"; return; fi
  run "$mut" "$@"
  if broken; then flunk "mutant $name" "HARNESS: the mutated script is broken (rc=$rc): ${out:0:100}"; return; fi
  # p693 guard: the mutated script must parse and show no crash signature; only a clean run that LOST the finding is a kill.
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$mut" || [[ $out == *"command not found"* || $out == *"syntax error"* || $out == *SyntaxError* || $out == *"unbound variable"* || $out == *"bad substitution"* ]]; then flunk "mutant $name" "the mutated script does not parse or crashed (guard); not counted as caught: rc=$rc ${out:0:100}"; return; fi
  # p693 POSITIVE: the exact degraded outcome, measured by running the mutants: another rule's FAIL at rc 1, or the tokenizer failing closed at rc 2; an empty or neutered run is neither
  if ! { [[ $rc == 1 && $out == *"FAIL "* ]] || [[ $rc == 2 && $out == *"cannot tokenize"* ]]; }; then flunk "mutant $name" "the mutant shows no degraded verdict (guard); not counted as caught: rc=$rc ${out:0:100}"; return; fi
  if [[ $out != *"$want"* ]]; then pass "mutant $name: the finding is gone"
  else flunk "mutant $name" "survived: rc=$rc ${out:0:120}"; fi
  [[ $out != *"$want"* ]] && echo "MUTATION-RED: $name"
}

# emutant NAME SCRIPT OLD NEW FILE...: for a check whose red case is EXIT 2 (the file could not be judged): the control must be exit 2, the mutant must
# not be (the file is judged anyway) and must not crash
emutant() {
  local name="$1" script="$2" old="$3" new="$4"; shift 4
  n=$((n + 1)); local ctl="$tmp/ctl$n.sh" mut="$tmp/mut$n.sh"
  cp "$script" "$ctl"
  if ! patch "$script" "$mut" "$old" "$new"; then flunk "mutant $name" "the patch did not apply exactly once: the case would be vacuous"; return; fi
  run "$ctl" "$@"
  if [[ $rc != 2 ]]; then flunk "mutant $name" "its control is not exit 2: rc=$rc ${out:0:120}"; return; fi
  run "$mut" "$@"
  if broken; then flunk "mutant $name" "HARNESS: the mutated script is broken (rc=$rc): ${out:0:100}"; return; fi
  if [[ $rc != 2 ]]; then pass "mutant $name: exit 2 is gone"
  else flunk "mutant $name" "survived: rc=$rc ${out:0:120}"; fi
}

# ---- the DDL lint: one red case per rule, one good file, and the empty-directory rules
rules=(INDEX-NOT-CONCURRENTLY:index_not_concurrently CONCURRENTLY-IN-TRANSACTION:concurrently_in_transaction
  ADD-COLUMN-NOT-NULL-NO-DEFAULT:add_column_not_null_no_default CONSTRAINT-NOT-VALID:constraint_not_valid
  ALTER-COLUMN-TYPE:alter_column_type NO-LOCK-TIMEOUT:no_lock_timeout DROP-WITHOUT-ACK:drop_without_ack
  ADD-UNIQUE-PK-BUILDS-INDEX:add_unique_builds_index SET-NOT-NULL-SCANS:set_not_null_scans
  NO-REASON:suppression_without_reason UNKNOWN-RULE:suppression_unknown_rule
  ADD-COLUMN-REWRITES:add_column_volatile_default RENAME-WITHOUT-ACK:rename_column UNBOUNDED-DML:update_without_where
  BLOCKING-MAINTENANCE:reindex_blocks PRIVILEGED-STATEMENT:create_role SETTING-CHANGE:set_search_path DYNAMIC-SQL:do_block
  FILE-ACCESS:copy_from_program DEFINER-WITHOUT-SEARCH-PATH:definer_without_search_path UNRECOGNISED-STATEMENT:unrecognised_statement
  FUNCTION-NOT-ALLOWLISTED:function_pg_read_file_in_insert PSQL-META:psql_meta_command EMPTY-MIGRATION:empty_migration UNUSED-SUPPRESSION:suppression_unused)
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
    NO-LOCK-TIMEOUT) mutant "$rule check disabled" "$lint" '    if pending_lock:' '    if False:' "FAIL $rule " "$file" ;;
    NO-REASON) mutant "$rule check disabled" "$lint" '        elif len(reason) < MIN_REASON:' '        elif False:' "FAIL $rule " "$file" ;;
    UNKNOWN-RULE) mutant "$rule check disabled" "$lint" '            findings.append((ln, "UNKNOWN-RULE", ' '            (lambda x: None)((ln, "UNKNOWN-RULE", ' "FAIL $rule " "$file" ;;
    PSQL-META) smutant "$rule check disabled" "$lint" '        if x.k == "p" and x.v == "\\":' '        if False:' "FAIL $rule " "$file" ;;
    EMPTY-MIGRATION) mutant "$rule check disabled" "$lint" '    if not stmts:' '    if False:' "FAIL $rule " "$file" ;;
    UNUSED-SUPPRESSION) mutant "$rule check disabled" "$lint" '        if not a["used"]:' '        if False:' "FAIL $rule " "$file" ;;
    *) mutant "$rule flag disabled" "$lint" "$flagline" "            if rule != \"$rule\" and not allowed(rule, first, last):" "FAIL $rule " "$file" ;;
  esac
done
red "lint: a comment before a statement does not hide it" "FAIL INDEX-NOT-CONCURRENTLY " "$lint" "$fx/bad/comment_before_statement.sql"
mutant "a -- comment swallows the rest of the file, not its line" "$lint" '            while j < n and raw[j] not in "\r\n":' '            while j < n:' "FAIL INDEX-NOT-CONCURRENTLY " "$fx/bad/comment_before_statement.sql"
mutant "the suppression needs no reason" "$lint" '        elif len(reason) < MIN_REASON:' '        elif False:' "FAIL DROP-WITHOUT-ACK " "$fx/bad/suppression_without_reason.sql"
mutant "the zero-file failure removed" "$lint" '    print("FAIL EMPTY: scanned 0 files' '    sys.exit(0); print("FAIL EMPTY: scanned 0 files' "FAIL EMPTY" "$tmp/empty"
# a mutant of the decoy case runs the other way: GREEN file turns RED when the checker stops understanding strings/comments
n=$((n + 1)); cp "$lint" "$tmp/ctl$n.sh"
run "$tmp/ctl$n.sh" "$fx/good/decoys_in_comments_and_strings.sql"
ctl_rc=$rc
if patch "$lint" "$tmp/mut$n.sh" '        if c == "'"'"'":' '        if False:'; then
  run "$tmp/mut$n.sh" "$fx/good/decoys_in_comments_and_strings.sql"
  [[ $ctl_rc == 0 && $rc == 1 ]] && ! broken && pass "mutant string-literal blanking removed: the decoy file goes red (control green)" || flunk "mutant string-literal blanking removed" "control rc=$ctl_rc, mutant rc=$rc"
else flunk "mutant string-literal blanking removed" "the patch did not apply exactly once"; fi

# ---- the second round: false negatives and false positives
red "lint: CREATE TABLE IF NOT EXISTS counts as an existing table" "FAIL INDEX-NOT-CONCURRENTLY " "$lint" "$fx/bad/create_table_if_not_exists_then_index.sql"
red "lint: an E'...\\'...' literal does not hide the next statement" "FAIL INDEX-NOT-CONCURRENTLY " "$lint" "$fx/bad/escape_string_hides_statement.sql"
red "lint: a suppression at the end of a line does not leak to the next statement" "FAIL DROP-WITHOUT-ACK " "$lint" "$fx/bad/suppression_leaks_to_next_statement.sql"
red "lint: SET lock_timeout = 0 does not satisfy NO-LOCK-TIMEOUT" "FAIL NO-LOCK-TIMEOUT " "$lint" "$fx/bad/lock_timeout_zero.sql"
red "lint: a DROP in the up section of a goose file is flagged" "FAIL DROP-WITHOUT-ACK " "$lint" "$fx/bad/drop_in_up_section_of_goose.sql"
green "lint: a goose Down section's DROP, NOT NULL / UNIQUE / SET NOT NULL on a table made in the same file: clean" "$lint" "$fx/good/goose_down_section.sql"
green "lint: the safe forms (USING INDEX, suppressions on their own statement, nested comment, E-string) are clean" "$lint" "$fx/good/safe_forms_for_new_rules.sql"
mutant "IF NOT EXISTS tables counted as new" "$lint" '                elif not ine:' '                elif True:' "FAIL INDEX-NOT-CONCURRENTLY " "$fx/bad/create_table_if_not_exists_then_index.sql"
M2=1 smutant "E-string backslash escapes ignored (the file no longer tokenises: it fails closed, exit 2)" "$lint" 'esc = i > 0 and raw[i - 1] in "eE"' 'esc = False and raw[i - 1] in "eE"' "FAIL INDEX-NOT-CONCURRENTLY " "$fx/bad/escape_string_hides_statement.sql"
mutant "a suppression also covers the following statement" "$lint" 'a["rule"] == rule and a["tgt"] == idx' 'a["rule"] == rule and a["tgt"] in (idx, idx - 1)' "FAIL DROP-WITHOUT-ACK " "$fx/bad/suppression_leaks_to_next_statement.sql"
mutant "lock_timeout = 0 accepted" "$lint" '    return 0 < ms <= LOCK_MAX_MS' '    return True' "FAIL NO-LOCK-TIMEOUT " "$fx/bad/lock_timeout_zero.sql"
imutant "the goose Down marker not recognised" "$lint" 'if DOWN.search(ctext) and down_line is None:' 'if False:' "$fx/good/goose_down_section.sql"
imutant "NOT NULL flagged on a table made in the same file" "$lint" 'elif not on_new:' 'elif True:' "$fx/good/goose_down_section.sql"
imutant "block comments do not nest" "$lint" '                if raw.startswith("/*", j):' '                if False:' "$fx/good/safe_forms_for_new_rules.sql"

# ---- the closed-world pass (FLX-style audit of the oldest lint): every hole found by an input, its fixture, its mutation
# rl RULE FILE...: exit 1 and `FAIL RULE`; also: every finding is of that one rule
only() {
  local name="$1" rule="$2"; shift 2
  red "$name" "FAIL $rule " "$lint" "$@"
  local other; other="$(grep '^FAIL ' <<<"$out" | grep -vc "^FAIL $rule ")"
  [[ $other == 0 ]] || flunk "$name: only $rule" "$other findings of other rules"
}
b="$fx/bad"
only "lint: a \$tag\$ inside an identifier is not a dollar quote (it hid the statement between two names)" INDEX-NOT-CONCURRENTLY "$b/dollar_in_identifier_hides_statement.sql"
only "lint: a \$ in a table name does not defeat the ALTER TABLE match" ALTER-COLUMN-TYPE "$b/identifier_with_dollar_sign.sql"
only "lint: ALTER TABLE t * (descendants) does not hide the action" ALTER-COLUMN-TYPE "$b/alter_table_star_descendants.sql"
only "lint: a quoted name holding a parenthesis does not merge the actions" ALTER-COLUMN-TYPE "$b/quoted_identifier_with_paren.sql"
only "lint: \"Customers\" and customers are two tables" INDEX-NOT-CONCURRENTLY "$b/quoted_name_differs_by_case.sql"
only "lint: SET LOCAL lock_timeout outside a transaction does not satisfy NO-LOCK-TIMEOUT" NO-LOCK-TIMEOUT "$b/set_local_outside_transaction.sql"
only "lint: SET LOCAL lock_timeout ends at COMMIT" NO-LOCK-TIMEOUT "$b/set_local_ends_at_commit.sql"
only "lint: a lock_timeout SET inside a rolled-back transaction does not count" NO-LOCK-TIMEOUT "$b/lock_timeout_set_then_rolled_back.sql"
only "lint: RESET lock_timeout switches the timeout off again" NO-LOCK-TIMEOUT "$b/lock_timeout_reset.sql"
only "lint: a lock_timeout above five minutes is not a bound" NO-LOCK-TIMEOUT "$b/lock_timeout_too_long.sql"
only "lint: COMMIT AND CHAIN stays inside a transaction" CONCURRENTLY-IN-TRANSACTION "$b/commit_and_chain_stays_in_transaction.sql"
only "lint: CHECK (NOT valid) over a column called valid is not NOT VALID" CONSTRAINT-NOT-VALID "$b/check_not_valid_names_a_column.sql"
only "lint: ADD CONSTRAINT ... NOT NULL (PostgreSQL 18) scans like SET NOT NULL" SET-NOT-NULL-SCANS "$b/add_not_null_constraint_scans.sql"
only "lint: ADD EXCLUDE builds an index under a write lock" ADD-UNIQUE-PK-BUILDS-INDEX "$b/add_exclude_builds_index.sql"
only "lint: DROP INDEX without CONCURRENTLY needs an acknowledgement" DROP-WITHOUT-ACK "$b/drop_index_without_ack.sql"
only "lint: TRUNCATE needs an acknowledgement" DROP-WITHOUT-ACK "$b/truncate_without_ack.sql"
only "lint: DELETE without WHERE is unbounded" UNBOUNDED-DML "$b/delete_without_where.sql"
only "lint: REFRESH MATERIALIZED VIEW without CONCURRENTLY blocks" BLOCKING-MAINTENANCE "$b/refresh_matview_blocks.sql"
only "lint: VACUUM FULL blocks" BLOCKING-MAINTENANCE "$b/vacuum_full_rewrites.sql"
only "lint: LOCK TABLE blocks" BLOCKING-MAINTENANCE "$b/lock_table_explicit.sql"
only "lint: GRANT to PUBLIC is a privileged statement" PRIVILEGED-STATEMENT "$b/grant_to_public.sql"
only "lint: SET ROLE is a privileged statement" PRIVILEGED-STATEMENT "$b/set_role.sql"
only "lint: ALTER SYSTEM is a setting change" SETTING-CHANGE "$b/alter_system.sql"
only "lint: a function body that EXECUTEs is dynamic SQL" DYNAMIC-SQL "$b/function_body_executes.sql"
red "lint: a SELECT that calls a function is not a statement the lint knows" "FAIL UNRECOGNISED-STATEMENT " "$lint" "$b/select_calls_a_function.sql"
only "lint: a SELECT that is not bare literals is not a statement the lint knows" UNRECOGNISED-STATEMENT "$b/select_not_bare_literals.sql"
only "lint: a :variable is psql, not SQL" PSQL-META "$b/psql_variable.sql"
red "lint: a suppression with a 7-character reason is NO-REASON" "FAIL NO-REASON " "$lint" "$b/suppression_reason_too_short.sql"
red "lint: that too-short suppression leaves the DROP it sat on flagged" "FAIL DROP-WITHOUT-ACK " "$lint" "$b/suppression_reason_too_short.sql"
red "lint: the suppression that leaked past its statement is itself UNUSED" "FAIL UNUSED-SUPPRESSION " "$lint" "$b/suppression_leaks_to_next_statement.sql"
red "lint: a BOM glues to the first statement and the statement is refused" "FAIL UNRECOGNISED-STATEMENT " "$lint" "$b/bom_glues_to_first_statement.sql"
green "lint: every safe form of the new rules, and decoys of a backslash, a :name, a \$ in names and a prefix dollar tag, are clean" "$lint" "$fx/good/closed_world_safe_forms.sql"
# the function allowlist (closed world over expressions), nested data-modifying statements, ENABLE/DISABLE, VALIDATE, savepoints
for f in function_in_insert_values function_dblink_in_from function_in_ctas function_in_matview function_schema_qualified_name function_quoted_name function_operator_call function_regproc_cast function_unknown_in_add_column_default function_in_check_constraint function_in_index_expression function_in_join_on; do
  only "lint: $f is a function outside the allowlist" FUNCTION-NOT-ALLOWLISTED "$b/$f.sql"
done
only "lint: a data-modifying WITH item inside INSERT without WHERE is as unbounded as the top-level form" UNBOUNDED-DML "$b/data_modifying_cte_in_insert.sql"
only "lint: a data-modifying WITH item inside a materialized view without WHERE" UNBOUNDED-DML "$b/data_modifying_cte_in_matview.sql"
for f in disable_row_level_security disable_trigger_all enable_always_trigger disable_rule no_force_row_level_security; do
  only "lint: $f switches enforcement off" PRIVILEGED-STATEMENT "$b/$f.sql"
done
only "lint: VALIDATE CONSTRAINT in the transaction of its own ADD ... NOT VALID" CONSTRAINT-NOT-VALID "$b/validate_in_the_transaction_of_its_not_valid.sql"
only "lint: ROLLBACK TO SAVEPOINT undoes a SET LOCAL lock_timeout" NO-LOCK-TIMEOUT "$b/lock_timeout_undone_by_rollback_to_savepoint.sql"
only "lint: an array slice [1:2] is read as a psql variable (as psql does)" PSQL-META "$b/array_slice_is_a_psql_variable.sql"
for f in function_next_to_on_conflict function_next_to_grouping_sets function_next_to_current_timestamp function_next_to_like_and_window function_named_like_a_keyword trigger_runs_a_function_not_created_here; do
  only "lint: $f: the lookalike is syntax, the real unknown function beside it is still flagged" FUNCTION-NOT-ALLOWLISTED "$b/$f.sql"
done
run "$lint" "$fx/good/realistic_seed_and_ddl_syntax.sql"
[[ $rc == 0 && $out == *"(1 files, 0 suppressed)"* ]] && pass "lint: a realistic seed/DDL migration with 54 keyword-then-parenthesis forms and 6 type modifiers is clean with zero suppressions" || flunk "lint: the realistic syntax migration" "rc=$rc ${out:0:200}"
# inputs that are bytes, not text: generated here
g="$tmp/gen"; mkdir -p "$g"
P="SET lock_timeout = '5s';"
printf '%s\n-- a comment ended by a bare carriage return\rCREATE INDEX customers_age ON app.customers (age);\n' "$P" > "$g/cr.sql"
red "lint: a bare \\r ends a -- comment (the server does), so the statement after it is read" "FAIL INDEX-NOT-CONCURRENTLY " "$lint" "$g/cr.sql"
printf '%s\r\nCREATE INDEX customers_age ON app.customers (age);\r\n' "$P" > "$g/crlf.sql"
red "lint: CRLF line ends are line ends" "FAIL INDEX-NOT-CONCURRENTLY " "$lint" "$g/crlf.sql"
printf '%s\nDROP\xc2\xa0TABLE app.t;\n' "$P" > "$g/nbsp.sql"
red "lint: a no-break space is part of an identifier, as in the server: the statement is not a DROP and is refused" "FAIL UNRECOGNISED-STATEMENT " "$lint" "$g/nbsp.sql"
printf '%s\nSELECT 1; /* open\nCREATE INDEX customers_age ON app.customers (age);\n' "$P" > "$g/e1.sql"
printf "%s\nSELECT 'open;\nCREATE INDEX customers_age ON app.customers (age);\n" "$P" > "$g/e2.sql"
printf '%s\nSELECT "open;\nCREATE INDEX customers_age ON app.customers (age);\n' "$P" > "$g/e3.sql"
printf '%s\nSELECT $a$ open;\nCREATE INDEX customers_age ON app.customers (age);\n' "$P" > "$g/e4.sql"
printf '%s\nSELECT 1;\x00\nCREATE INDEX customers_age ON app.customers (age);\n' "$P" > "$g/e5.sql"
printf '%s\n-- \xff\xfe not utf-8\nSELECT 1;\n' "$P" > "$g/e6.sql"
k=0
for e in e1:"unterminated /* comment" e2:"unterminated string" e3:"unterminated quoted identifier" e4:"unterminated dollar" e5:"NUL byte" e6:"cannot read"; do
  k=$((k + 1)); run "$lint" "$g/${e%%:*}.sql"
  [[ $rc == 2 && $out == *"${e#*:}"* ]] && pass "lint: ${e#*:} is exit 2 (nothing judged), never a pass or a finding" || flunk "lint: ${e#*:}" "rc=$rc ${out:0:140}"
done
: > "$g/empty0.sql"
red "lint: a zero-byte file is a finding, not a pass" "FAIL EMPTY-MIGRATION " "$lint" "$g/empty0.sql"
mkdir -p "$g/d/0001_dir.sql"; printf '%s\nSELECT 1;\n' "$P" > "$g/d/0001_dir.sql/x.sql"
run "$lint" "$g/d"; [[ $rc == 2 && $out == *"directory named *.sql"* ]] && pass "lint: a directory named *.sql is exit 2" || flunk "lint: a directory named *.sql" "rc=$rc ${out:0:140}"
mkdir -p "$g/s/real"; printf '%s\nCREATE INDEX customers_age ON app.customers (age);\n' "$P" > "$g/s/real/x.sql"; ln -s "$g/s/real" "$g/s/link"
run "$lint" "$g/s"; [[ $rc == 2 && $out == *"symlink to a directory"* ]] && pass "lint: a symlinked directory (not followed) is exit 2, not silently unscanned" || flunk "lint: a symlinked directory" "rc=$rc ${out:0:140}"
# hostile file names: spaces, a leading dash, glob characters, a newline that would forge a finding line
mkdir -p "$g/h"; bad_sql="$P
CREATE INDEX customers_age ON app.customers (age);"
printf '%s\n' "$bad_sql" > "$g/h/-lead.sql"; printf '%s\n' "$bad_sql" > "$g/h/sp ace[1]*.sql"; printf '%s\n' "$bad_sql" > "$g/h/nl
FAIL FORGED x.sql"
run "$lint" -- "$g/h/-lead.sql" "$g/h/sp ace[1]*.sql" "$g/h/nl
FAIL FORGED x.sql"
nfail="$(grep -c '^FAIL ' <<<"$out")"
[[ $rc == 1 && $nfail == 3 ]] && ! grep -q '^FAIL FORGED' <<<"$out" && pass "lint: hostile file names (dash, space, glob, newline) are scanned, quoted and cannot forge a finding" || flunk "lint: hostile file names" "rc=$rc fails=$nfail ${out:0:200}"
run "$lint" -x "$g/h"; [[ $rc == 2 ]] && pass "lint: an unknown option is a usage error (exit 2)" || flunk "lint: unknown option" "rc=$rc"
run "$lint" -- -lead.sql; [[ $rc == 1 && $out == *"FAIL EMPTY"* ]] && pass "lint: after -- a leading-dash name is a path (missing: nothing scanned)" || flunk "lint: -- then a dash name" "rc=$rc ${out:0:100}"
# a suppression the lint honours is printed and counted
run "$lint" "$fx/good/0001_all_good.sql"
[[ $rc == 0 && $out == *"SUPPRESSED DROP-WITHOUT-ACK "* && $out == *"1 suppressed)"* ]] && pass "lint: a honoured suppression is printed (SUPPRESSED) and counted in the last line" || flunk "lint: suppression accounting" "rc=$rc ${out:0:200}"
# the same suppression inside a string or a /* */ comment is text: it silences nothing
printf "%s\nSELECT '-- ddl-lint: allow drop-without-ack in a string for no reason at all';\n/* -- ddl-lint: allow drop-without-ack inside a block comment really */\nDROP TABLE app.old_things;\n" "$P" > "$g/sup.sql"
red "lint: a suppression inside a string or a block comment is not a suppression" "FAIL DROP-WITHOUT-ACK " "$lint" "$g/sup.sql"
# the shipped migrations stay clean (the runner checksums them: their bytes are never edited to please a rule)
green "lint: the shipped outbox migrations are clean under every rule" "$lint" "$here/../../db/outbox/migrations"

# ---- the harness checks itself (strict rule): a no-op edit that APPLIES must be reported as survived, and an edit that BREAKS the script must be a harness failure
expect_flunk() { # NAME HELPER ARGS...: the helper must report exactly one FAILURE (which is then the pass of this case)
  local name="$1"; shift
  if [[ -n $CNT ]]; then pass "self-check: $name"; return 0; fi
  local b0=$bad o0=$ok; "$@" >/dev/null
  if ((bad == b0 + 1 && ok == o0)); then bad=$b0; pass "self-check: $name"; else flunk "self-check: $name" "the harness did not report the edit"; fi
}
expect_flunk "mutant: an edit that changes nothing survives" mutant "noop" "$lint" '    if not stmts:' '    if not stmts:  # noop' "FAIL INDEX-NOT-CONCURRENTLY " "$b/index_not_concurrently.sql"
expect_flunk "mutant: an edit that breaks the script is a harness failure" mutant "broken" "$lint" '    if not stmts:' '    if not stmts ::' "FAIL INDEX-NOT-CONCURRENTLY " "$b/index_not_concurrently.sql"
expect_flunk "imutant: an edit that changes nothing survives" imutant "noop" "$lint" '    if not stmts:' '    if not stmts:  # noop' "$fx/good/0001_all_good.sql"
expect_flunk "imutant: an edit that breaks the script is a harness failure" imutant "broken" "$lint" '    if not stmts:' '    if not stmts ::' "$fx/good/0001_all_good.sql"
expect_flunk "smutant: an edit that changes nothing survives" smutant "noop" "$lint" '    if not stmts:' '    if not stmts:  # noop' "FAIL INDEX-NOT-CONCURRENTLY " "$b/index_not_concurrently.sql"
expect_flunk "smutant: an edit that breaks the script is a harness failure" smutant "broken" "$lint" '    if not stmts:' '    if not stmts ::' "FAIL INDEX-NOT-CONCURRENTLY " "$b/index_not_concurrently.sql"
expect_flunk "emutant: an edit that changes nothing survives" emutant "noop" "$lint" '    if not stmts:' '    if not stmts:  # noop' "$g/e1.sql"
expect_flunk "emutant: an edit that breaks the script is a harness failure" emutant "broken" "$lint" '    if not stmts:' '    if not stmts ::' "$g/e1.sql"

# ---- mutations of the closed-world pass (each: the red case loses its finding, control red)
mutant "\$ no longer an identifier character (a \$tag\$ inside a name opens a quote again)" "$lint" 'WORD = re.compile(r"[A-Za-z_\x80-\U0010ffff][A-Za-z0-9_$\x80-\U0010ffff]*")' 'WORD = re.compile(r"[A-Za-z_\x80-\U0010ffff][A-Za-z0-9_\x80-\U0010ffff]*")' "FAIL INDEX-NOT-CONCURRENTLY " "$b/dollar_in_identifier_hides_statement.sql"
mutant "a BOM / no-break space read as whitespace" "$lint" '        if c in " \t\r\f\v":' '        if c in " \t\r\f\v﻿":' "FAIL UNRECOGNISED-STATEMENT " "$b/bom_glues_to_first_statement.sql"
mutant "a -- comment ends only at \\n (a bare \\r is no line end)" "$lint" '            while j < n and raw[j] not in "\r\n":' '            while j < n and raw[j] != "\n":' "FAIL INDEX-NOT-CONCURRENTLY " "$g/cr.sql"
mutant "quoted names fold to lower case" "$lint" '    return t.v
' '    return t.v.lower()
' "FAIL INDEX-NOT-CONCURRENTLY " "$b/quoted_name_differs_by_case.sql"
mutant "a parenthesis inside a quoted name counts as nesting" "$lint" '    parts, depth, cur = [], 0, []
    for x in t:
        if x.k == "p" and x.v == "(":' '    parts, depth, cur = [], 0, []
    for x in t:
        if "(" in x.v:' "FAIL ALTER-COLUMN-TYPE " "$b/quoted_identifier_with_paren.sql"
smutant "the * after the table name not skipped" "$lint" 'if i < len(t) and t[i].k == "p" and t[i].v == "*":' 'if False:' "FAIL ALTER-COLUMN-TYPE " "$b/alter_table_star_descendants.sql"
mutant "SET LOCAL counted outside a transaction" "$lint" '                        if in_tx:
                            loc = ok' '                        if True:
                            loc = ok' "FAIL NO-LOCK-TIMEOUT " "$b/set_local_outside_transaction.sql"
mutant "SET LOCAL survives COMMIT" "$lint" '                loc, sp, nv_tx = None, [], set()
                chain =' '                sp, nv_tx = [], set()
                chain =' "FAIL NO-LOCK-TIMEOUT " "$b/set_local_ends_at_commit.sql"
mutant "ROLLBACK does not undo a SET" "$lint" '                    sess = snap' '                    pass' "FAIL NO-LOCK-TIMEOUT " "$b/lock_timeout_set_then_rolled_back.sql"
mutant "RESET lock_timeout ignored" "$lint" '                if w0 == "RESET":
                    sess, loc = False, None' '                if w0 == "RESET":
                    pass' "FAIL NO-LOCK-TIMEOUT " "$b/lock_timeout_reset.sql"
mutant "no upper bound on lock_timeout" "$lint" '    return 0 < ms <= LOCK_MAX_MS' '    return 0 < ms' "FAIL NO-LOCK-TIMEOUT " "$b/lock_timeout_too_long.sql"
mutant "COMMIT AND CHAIN ends the transaction" "$lint" 'in_tx, snap = chain and in_tx, sess' 'in_tx, snap = False, sess' "FAIL CONCURRENTLY-IN-TRANSACTION " "$b/commit_and_chain_stays_in_transaction.sql"
mutant "NOT VALID searched inside parentheses too" "$lint" 'd0 = words(depth0(a))' 'd0 = words(a)' "FAIL CONSTRAINT-NOT-VALID " "$b/check_not_valid_names_a_column.sql"
mutant "ADD NOT NULL not read" "$lint" 'elif head == "NOT" and Wa[k + 1:k + 2] == ["NULL"]' 'elif False and Wa[k + 1:k + 2] == ["NULL"]' "FAIL SET-NOT-NULL-SCANS " "$b/add_not_null_constraint_scans.sql"
mutant "EXCLUDE not read as an index build" "$lint" 'head in ("UNIQUE", "PRIMARY", "EXCLUDE")' 'head in ("UNIQUE", "PRIMARY")' "FAIL ADD-UNIQUE-PK-BUILDS-INDEX " "$b/add_exclude_builds_index.sql"
mutant "the closed world: an unknown statement is a pass" "$lint" '            unknown("a statement starting with' '            (lambda *a: None)("a statement starting with' "FAIL UNRECOGNISED-STATEMENT " "$b/unrecognised_statement.sql"
mutant "a SELECT of anything is a pass" "$lint" 'elif w0 == "SELECT" and all(' 'elif w0 == "SELECT" or all(' "FAIL UNRECOGNISED-STATEMENT " "$b/select_not_bare_literals.sql"
smutant "the :variable check removed" "$lint" 'elif x.k == "p" and x.v == ":" and nxt is not None and nxt.pos == x.pos + 1:' 'elif False:' "FAIL PSQL-META " "$b/psql_variable.sql"
emutant "an unterminated block comment is a pass" "$lint" 'raise LexError("unterminated /* comment (opened at line %d)" % ln0)' 'pass' "$g/e1.sql"
emutant "an unterminated string is a pass" "$lint" 'raise LexError("unterminated string literal (opened at line %d)" % ln0)' 'break' "$g/e2.sql"
emutant "an unterminated quoted identifier is a pass" "$lint" 'raise LexError("unterminated quoted identifier (opened at line %d)" % ln0)' 'break' "$g/e3.sql"
emutant "an unterminated dollar quote is a pass" "$lint" 'raise LexError("unterminated dollar-quoted string %s (opened at line %d)" % (tag, ln0))' 'j = n - len(tag)' "$g/e4.sql"
emutant "a NUL byte is a pass" "$lint" 'raise LexError("a NUL byte at line %d" % line)' 'pass' "$g/e5.sql"
emutant "undecodable bytes are replaced, not refused" "$lint" 'raw = fh.read().decode("utf-8")' 'raw = fh.read().decode("utf-8", "replace")' "$g/e6.sql"
emutant "an error ends in exit 0" "$lint" 'a lint that could not read is not a pass)" % len(errors))
    sys.exit(2)' 'a lint that could not read is not a pass)" % len(errors))
    sys.exit(0)' "$g/d"
emutant "a directory named *.sql is not an error" "$lint" '                elif d.lower().endswith(".sql"):' '                elif False:' "$g/d"
emutant "a symlinked directory is not an error" "$lint" '                if os.path.islink(full):' '                if False:' "$g/s"
mutant "the function scan removed" "$lint" '            names = call_findings(t, W)' '            names = []' "FAIL FUNCTION-NOT-ALLOWLISTED " "$b/function_pg_read_file_in_insert.sql"
mutant "a schema-qualified name counts as the bare one" "$lint" '(single and parts[0] in ALLOWED_FUNCS) or ' '(parts[-1] in ALLOWED_FUNCS) or ' "FAIL FUNCTION-NOT-ALLOWLISTED " "$b/function_schema_qualified_name.sql"
mutant "a quoted function name is not a call" "$lint" 'if not (x.k == "p" and x.v == "(" and k > 0 and t[k - 1].k in ("w", "q", "u")):' 'if not (x.k == "p" and x.v == "(" and k > 0 and t[k - 1].k in ("w",)):' "FAIL FUNCTION-NOT-ALLOWLISTED " "$b/function_quoted_name.sql"
mutant "OPERATOR(...) is no function call" "$lint" '            bad.append("OPERATOR(...)")' '            pass' "FAIL FUNCTION-NOT-ALLOWLISTED " "$b/function_operator_call.sql"
mutant "a cast to regproc is harmless" "$lint" '            bad.append("a cast to %s" % x.v)' '            pass' "FAIL FUNCTION-NOT-ALLOWLISTED " "$b/function_regproc_cast.sql"
mutant "the word after ON is a table name in a JOIN too" "$lint" '(pu == "ON" and is_index)' '(pu == "ON")' "FAIL FUNCTION-NOT-ALLOWLISTED " "$b/function_in_join_on.sql"
mutant "data-modifying WITH items not looked for" "$lint" '        for dk, sub in nested_dml(t, W):' '        for dk, sub in []:' "FAIL UNBOUNDED-DML " "$b/data_modifying_cte_in_insert.sql"
imutant "a nested DELETE with WHERE is flagged" "$lint" 'and not any(x.k == "w" and x.v.upper() == "WHERE" for x in depth0(sub)):' 'and True:' "$fx/good/closed_world_safe_forms.sql"
smutant "ENABLE/DISABLE forms not refused" "$lint" 'elif a0 in ("ENABLE", "DISABLE") or (a0 == "NO" and Wa[1:2] == ["FORCE"]):' 'elif False:' "FAIL PRIVILEGED-STATEMENT " "$b/disable_row_level_security.sql"
imutant "ENABLE ROW LEVEL SECURITY / ENABLE TRIGGER <name> not allowed" "$lint" 'elif a0 == "ENABLE" and (Wa[1:4] == ["ROW", "LEVEL", "SECURITY"] or' 'elif False and (Wa[1:4] == ["ROW", "LEVEL", "SECURITY"] or' "$fx/good/closed_world_safe_forms.sql"
mutant "VALIDATE in the ADD transaction not flagged" "$lint" '                    if in_tx and key in nv_tx:' '                    if False:' "FAIL CONSTRAINT-NOT-VALID " "$b/validate_in_the_transaction_of_its_not_valid.sql"
mutant "an ADD ... NOT VALID is not remembered for its transaction" "$lint" '                        if in_tx and has_seq(d0, "NOT", "VALID"):' '                        if False:' "FAIL CONSTRAINT-NOT-VALID " "$b/validate_in_the_transaction_of_its_not_valid.sql"
mutant "ROLLBACK TO SAVEPOINT does not restore the SETs" "$lint" '                    _, sess, loc = sp[hit[-1]]' '                    pass' "FAIL NO-LOCK-TIMEOUT " "$b/lock_timeout_undone_by_rollback_to_savepoint.sql"
imutant "stable pg_current_xact_id() in ADD COLUMN DEFAULT read as volatile" "$lint" '"timeofday", "nextval", "setseed")' '"timeofday", "nextval", "setseed", "pg_current_xact_id")' "$fx/good/closed_world_safe_forms.sql"
imutant "LOCALTIMESTAMP removed from the syntax keywords" "$lint" 'LOCALTIME LOCALTIMESTAMP NOT' 'LOCALTIME NOT' "$fx/good/realistic_seed_and_ddl_syntax.sql"
imutant "VALUES removed from the syntax keywords" "$lint" 'VALUES WHEN WHERE' 'WHEN WHERE' "$fx/good/realistic_seed_and_ddl_syntax.sql"
imutant "LATERAL removed from the syntax keywords" "$lint" 'LATERAL LIMIT' 'LIMIT' "$fx/good/realistic_seed_and_ddl_syntax.sql"
imutant "TO removed from the syntax keywords" "$lint" 'THEN TO UNION' 'THEN UNION' "$fx/good/realistic_seed_and_ddl_syntax.sql"
imutant "ON CONFLICT no longer syntax" "$lint" '        return pu == "ON"' '        return False' "$fx/good/realistic_seed_and_ddl_syntax.sql"
imutant "ROLLUP/CUBE no longer syntax" "$lint" '        return "GROUP" in W' '        return False' "$fx/good/realistic_seed_and_ddl_syntax.sql"
imutant "LIKE/JOIN/OVERLAPS/SET after an operand no longer syntax" "$lint" '    return p.k in ("q", "n", "s", "d") or (p.k == "p" and p.v in ")]") or (p.k == "w" and pu not in CLAUSE_WORDS)' '    return False' "$fx/good/realistic_seed_and_ddl_syntax.sql"
mutant "a keyword-named function is syntax anywhere" "$lint" '(up in KW_CONTEXT and ctx_ok(up, t, k - 1, W))' '(up in KW_CONTEXT)' "FAIL FUNCTION-NOT-ALLOWLISTED " "$b/function_named_like_a_keyword.sql"
mutant "a trigger may run any function" "$lint" '                        if fkey not in FN_SEEN:' '                        if False:' "FAIL FUNCTION-NOT-ALLOWLISTED " "$b/trigger_runs_a_function_not_created_here.sql"
imutant "created functions are not remembered for triggers" "$lint" '                    FN_SEEN.add(fkey)' '                    pass' "$fx/good/realistic_seed_and_ddl_syntax.sql"
imutant "a U&\"...\" identifier read as three tokens" "$lint" 'if i >= 2 and raw[i - 1] == "&" and raw[i - 2] in "uU" and (i < 3 or not isid(raw[i - 3])):' 'if False:' "$fx/good/closed_world_safe_forms.sql"
imutant "a comment-like or backslash text inside a string read as code" "$lint" '        if c == "'"'"'":' '        if c == "\x01":' "$fx/good/closed_world_safe_forms.sql"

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
  [[ $rc == 1 ]] && ! broken && pass "mutant conf checker: comments not stripped: the trailing-comment file goes red (control green)" || flunk "mutant conf checker: comments not stripped" "survived rc=$rc"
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

# the count hook is this run: a nested DRY run (it executes no check) must count as many cases as this run reported, this case included
if [[ -n $CNT ]]; then pass "selftest-count: the count hook equals this run"
else
  hook="$(SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')"
  if [[ $hook == $((ok + bad + 1)) ]]; then pass "selftest-count: the count hook equals this run ($hook cases)"; else flunk "selftest-count: the count hook equals this run" "hook says '$hook', this run reported $((ok + bad + 1))"; fi
fi
[[ -z $CNT ]] || { echo "would run: $N ok"; exit 0; }
echo "$ok ok, $bad failed"
[[ $bad == 0 ]]
