#!/usr/bin/env bash
# mutation-noop-shim-selftest.sh -- scripts/mutation-noop-shim.sh over fake selftests:
#   one effective + one no-op `sed -i` -> rc 1, the no-op named (the effective one not); a clean selftest -> rc 0, "no-ops: 0";
#   a failing selftest with no no-op -> rc 2; a run-time-built expression is caught; a MUTATION of the hash compare (the shim's
#   `[ before = after ]` turned into `!=`) must make the detection case go RED.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the exit codes are the script's own contract, no ratified clause behind them.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); shim="$here/../mutation-noop-shim.sh"
S="$(mktemp -d "${TMPDIR:-/tmp}/noopshimst.XXXXXX")"; trap 'rm -rf "$S"' EXIT
ok=0 fail=0
chk() { # name cond(0=true)
  if [[ $2 -eq 0 ]]; then ok=$((ok+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }
cat >"$S/dirty.sh" <<'X'
#!/usr/bin/env bash
d=$(mktemp -d "${TMPDIR:-/tmp}/mutation-noop-shim.XXXXXX"); printf 'alpha=1\nbeta=2\n' >"$d/f"
sed -i.b 's/alpha=1/alpha=9/' "$d/f"
pat="gam"; sed -i.b "s/${pat}ma=3/x/" "$d/f"
rm -rf "$d"
X
cat >"$S/clean.sh" <<'X'
#!/usr/bin/env bash
d=$(mktemp -d "${TMPDIR:-/tmp}/mutation-noop-shim.XXXXXX"); printf 'alpha=1\n' >"$d/f"
sed -i.b 's/alpha=1/alpha=2/' "$d/f"; sed 's/zzz/y/' "$d/f" >/dev/null
rm -rf "$d"
X
printf '#!/usr/bin/env bash\nexit 3\n' >"$S/bad.sh"
out=$(bash "$shim" "$S/dirty.sh" 2>&1); rc=$?
chk "noop detected: rc 1" $((rc != 1))
if [[ $out == *'gam'*'ma=3'* ]]; then c=0; else c=1; fi; chk "noop detected: expression named" "$c"
if [[ $out == *'edits seen: 2, no-ops: 1'* ]]; then c=0; else c=1; fi; chk "noop detected: summary 2 seen, 1 no-op" "$c"
if [[ $out != *'alpha=9'* ]]; then c=0; else c=1; fi; chk "effective edit not reported" "$c"
out=$(bash "$shim" "$S/clean.sh" 2>&1); rc=$?
chk "clean: rc 0" $((rc != 0))
if [[ $out == *'edits seen: 1, no-ops: 0'* ]]; then c=0; else c=1; fi; chk "clean: summary 1 seen, 0 no-ops (non-inplace sed not counted)" "$c"
bash "$shim" "$S/bad.sh" >/dev/null 2>&1; chk "failing selftest, no no-op: rc 2" $(($? != 2))
# mutation of the hash compare (= to !=): the clean case then flags and the no-op-only case is missed, so our cases go RED
cp "$shim" "$S/mut.sh"
site='if [ "\${before[\$i]}" = "\$after" ]'
n=$(grep -cF -- "$site" "$S/mut.sh")
chk "mutation site present exactly once" $((n != 1))
body=$(<"$S/mut.sh"); printf '%s\n' "${body/"$site"/'if [ "\${before[\$i]}" != "\$after" ]'}" >"$S/mut.sh"
cmp -s "$shim" "$S/mut.sh"; chk "mutation changed the shim" $(($? != 1))
bash "$S/mut.sh" "$S/clean.sh" >/dev/null 2>&1; mrc=$?
chk "mutated compare: clean case no longer rc 0 (RED)" $((mrc == 0))
printf '#!/usr/bin/env bash\nd=$(mktemp -d "${TMPDIR:-/tmp}/mutation-noop-shim.XXXXXX"); echo a >"$d/f"; sed -i.b "s/q/r/" "$d/f"; rm -rf "$d"\n' >"$S/only.sh"
bash "$S/mut.sh" "$S/only.sh" >/dev/null 2>&1; mrc=$?
chk "mutated compare: no-op-only case no longer rc 1 (RED)" $((mrc == 1))
echo "mutation-noop-shim-selftest: $ok ok, $fail failed"; [[ $fail -eq 0 ]]
