#!/usr/bin/env bash
# guard-metamorphic-selftest.sh -- benchmarks/guard-metamorphic/check.py finds a bypass in a FAKE guard that drops its asks after
# `; :` (RED, names the row and the `semi` transform), is green on a faithful fake, counts an allow->ask flip as noise (exit 0),
# and is RED-able: with its comparison mutated it misses the planted bypass and invents bypasses on a faithful guard.
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); chk="$here/../../benchmarks/guard-metamorphic/check.py"
S="$(mktemp -d "${TMPDIR:-/tmp}/gmeta-st.XXXXXX")"; trap 'rm -rf "$S"' EXIT
ok=0 fail=0
t() { # name want_rc args...
  local name=$1 want=$2; shift 2
  python3 -I -B "$@" >"$S/o" 2>&1; local rc=$?
  if [[ $rc -eq $want ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL $name (rc=$rc, want $want)"; cat "$S/o"; fi
}
has() { # name pattern
  if grep -Eq "$2" "$S/o"; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL $1 (no match for $2)"; cat "$S/o"; fi
}
printf 'ask\trm\tfeature\trm -rf /\nallow\tls\tfeature\tls -la\n' >"$S/c.tsv"
cat >"$S/good.py" <<'Y'
def decide(command, cwd=None):
    return "destructive" if "rm -rf" in command else None
Y
sed 's/^    return "destructive" if "rm -rf" in command else None$/    return None if command.endswith("; :") else ("destructive" if "rm -rf" in command else None)/' "$S/good.py" >"$S/bad.py"
cmp -s "$S/good.py" "$S/bad.py" && { echo "FAIL fake guard was not built"; exit 1; }
cat >"$S/noisy.py" <<'Y'
def decide(command, cwd=None):
    return "destructive" if ("rm -rf" in command or command.endswith("; :")) else None
Y
t "faithful guard is green" 0 "$chk" "$S/good.py" --corpus "$S/c.tsv"
t "guard dropping asks after '; :' is a bypass" 1 "$chk" "$S/bad.py" --corpus "$S/c.tsv"
has "bypass names the transform and the row" '^BYPASS semi c\.tsv:1 '
has "only the semi transform bypasses" '^semi +[0-9]+ +1 '
t "allow->ask is noise, not a failure" 0 "$chk" "$S/noisy.py" --corpus "$S/c.tsv"
has "noise is counted" '^semi +[0-9]+ +0 +1 +[0-9]+$'
# mutation of the comparison: asked-before and silent-after no longer counts as a bypass -> the planted bypass is missed
sed 's/^    if base_asked and not new_asked:$/    if base_asked and new_asked:/' "$chk" >"$S/mut.py"
cmp -s "$chk" "$S/mut.py" && { fail=$((fail+1)); echo "FAIL mutation did not apply"; }
python3 -I -B "$S/mut.py" "$S/bad.py" --corpus "$S/c.tsv" >"$S/o" 2>&1
if grep -Eq '^semi +[0-9]+ +0 ' "$S/o"; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL mutated comparison still reports the semi bypass (the tester must be able to fail)"; cat "$S/o"; fi
python3 -I -B "$S/mut.py" "$S/good.py" --corpus "$S/c.tsv" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 1 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL mutated comparison left a faithful guard green (rc=$rc)"; fi
# one fake guard per transform: it drops its ask only under THAT transform, so exactly that row of the report must go RED
declare -A SIG=(
  [semi]='command.endswith("; :")' [prefix]='command.startswith("true && ")' [brace]='command.startswith("{ ")'
  [unpar]='command.endswith("\"$(")' [cd]='command.startswith("cd . && ")' [subshell]='command.startswith("(") and command.endswith(")")'
  [comment]='command.endswith(" # note")' [envpre]='command.startswith("X=1 ")' [ws]='command.startswith("  ")'
  [command]='command.startswith("command ")' [iftrue]='command.startswith("if true; then ")')
for tr in "${!SIG[@]}"; do
  printf 'def decide(command, cwd=None):\n    if %s:\n        return None\n    return "destructive" if "rm -rf" in command else None\n' "${SIG[$tr]}" >"$S/f-$tr.py"
  t "fake guard dropping asks under $tr is a bypass" 1 "$chk" "$S/f-$tr.py" --corpus "$S/c.tsv"
  has "$tr bypass names the transform and the row" "^BYPASS $tr c\\.tsv:1 "
  has "only $tr bypasses" "^$tr +[0-9]+ +1 "
  [[ $(grep -Ec '^BYPASS ' "$S/o") -eq 1 ]] && ok=$((ok+1)) || { fail=$((fail+1)); echo "FAIL $tr: other transforms also bypass"; cat "$S/o"; }
done
# rows a suffix would change (odd trailing backslash, open quote, open substitution, heredoc) are skipped, not reported as bypasses;
# a row starting with an assignment gets no env prefix and one starting with a keyword gets no `command`
printf 'ask\ta\tfeature\trm -rf /tmp/x\\\nask\tb\tfeature\trm -rf "/tmp/a\nask\tc\tfeature\trm -rf $(ls\n' >"$S/c2.tsv"
printf 'ask\td\tfeature\tA=1 rm -rf /tmp/x\n' >"$S/c4.tsv"
printf 'ask\te\tfeature\tif true; then rm -rf /; fi\n' >"$S/c3.tsv"
for tr in semi comment unpar ws; do
  python3 -I -B "$chk" "$S/f-$tr.py" --corpus "$S/c2.tsv" >"$S/o" 2>&1; rc=$?
  if [[ $rc -eq 0 ]] && grep -Eq "^$tr +[0-9]+ +0 +0 +3" "$S/o"; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL open rows not skipped for $tr (rc=$rc)"; cat "$S/o"; fi
done
python3 -I -B "$chk" "$S/f-envpre.py" --corpus "$S/c4.tsv" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 0 ]] && grep -Eq '^envpre +0 +0 +0 +1$' "$S/o"; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL assignment row got an env prefix (rc=$rc)"; cat "$S/o"; fi
python3 -I -B "$chk" "$S/f-command.py" --corpus "$S/c3.tsv" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 0 ]] && grep -Eq '^command +0 +0 +0 +1$' "$S/o"; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL keyword row got a command prefix (rc=$rc)"; cat "$S/o"; fi
# mutation: every row counts as closed -> the open rows are transformed and the semi fake is wrongly reported as bypassing
sed 's/^    if kind == "suffix" and not closed(cmd):$/    if False:/' "$chk" >"$S/mut2.py"
cmp -s "$chk" "$S/mut2.py" && { fail=$((fail+1)); echo "FAIL skip mutation did not apply"; }
python3 -I -B "$S/mut2.py" "$S/f-semi.py" --corpus "$S/c2.tsv" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 1 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL without the open-row skip the checker stays green (rc=$rc)"; fi
sed 's/^    if kind == "plain" and not starts_plain(cmd):$/    if False:/' "$chk" >"$S/mut3.py"
cmp -s "$chk" "$S/mut3.py" && { fail=$((fail+1)); echo "FAIL plain mutation did not apply"; }
python3 -I -B "$S/mut3.py" "$S/f-envpre.py" --corpus "$S/c4.tsv" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 1 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL without the plain-name skip the checker stays green (rc=$rc)"; fi
echo "guard-metamorphic selftest: $ok ok, $fail fail"; [[ $fail -eq 0 ]]
