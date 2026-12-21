#!/usr/bin/env bash
# counts-selftest.sh -- scripts/counts.py on a scratch tree (it never reads the real README):
#   a stale region is RED and named, --write fixes it and is idempotent, an unknown key, a README without
#   regions and a stale counts.json are RED, a tree that gains a module changes the count, and a copy of
#   the script whose comparison is removed (the mutation) passes the stale fixture -- which is what proves
#   the RED cases come from the comparison and not from something else. Ends with "N ok".
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../counts.py"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
ok=0 bad=0
pass() { ok=$((ok + 1)); }
fail() { printf 'FAIL %s\n' "$1"; bad=$((bad + 1)); }
run() { python3 -I -B "$1" "${@:2}" 2>&1; }

mk() { # mk DIR : a tiny tree with 2 skills, 1 agent, 2 modules of two kinds, 2 gates
  local d="$1"
  mkdir -p "$d/prod-a" "$d/prod-b" "$d/agents" "$d/scripts" "$d/prod-new/modules/svc" "$d/prod-new/modules/pg" "$d/.github/workflows"
  : > "$d/prod-a/SKILL.md"; : > "$d/prod-b/SKILL.md"; : > "$d/agents/prod-x.md"
  printf '{"id":"svc","unit_kind":"service"}\n' > "$d/prod-new/modules/svc/module.json"
  printf '{"id":"pg","unit_kind":"database"}\n' > "$d/prod-new/modules/pg/module.json"
  printf 'GATES=(\n  "one|echo 1"\n  "two|echo 2"\n)\n' > "$d/scripts/evidence-record.sh"
  : > "$d/.github/workflows/pr.yaml"
  printf '%s\n' '# T' 'Skills: <!-- counts:skills -->0<!-- /counts -->, modules: <!-- counts:modules -->0<!-- /counts -->.' > "$d/README.md"
}
chk() { run "$script" --check --root "$1" "${@:2}"; }

# 1 write then check is green; the regions hold the tree's numbers
d="$tmp/a"; mk "$d"
out="$(run "$script" --write --root "$d")"; rc=$?
[[ $rc -eq 0 && "$out" == *"wrote 2 region"* ]] && pass || fail "write failed: rc=$rc $out"
grep -q 'Skills: <!-- counts:skills -->2<!-- /counts -->, modules: <!-- counts:modules -->2<!-- /counts -->' "$d/README.md" && pass || fail "regions not rewritten: $(cat "$d/README.md")"
grep -q '"modules.database": 1' "$d/docs/counts.json" && grep -q '"gates": 2' "$d/docs/counts.json" && pass || fail "json lacks the kind or gate count"
out="$(chk "$d")"; rc=$?; [[ $rc -eq 0 && "$out" == *"counts: ok"* ]] && pass || fail "fresh tree not green: rc=$rc $out"

# 2 idempotent write: byte-identical
cp "$d/README.md" "$tmp/r1"; cp "$d/docs/counts.json" "$tmp/j1"
run "$script" --write --root "$d" >/dev/null
cmp -s "$tmp/r1" "$d/README.md" && cmp -s "$tmp/j1" "$d/docs/counts.json" && pass || fail "second write changed bytes"

# 3 a stale region is RED and named; the fresh region is not
sed -i.bak 's/counts:skills -->2/counts:skills -->9/' "$d/README.md"; rm -f "$d/README.md.bak"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 1 && "$out" == *"region 'skills' says '9', the tree says 2"* && "$out" != *"region 'modules'"* ]] && pass || fail "stale region not named alone: rc=$rc $out"

# 4 the mutation: comparison removed -> the same stale fixture passes (so case 3 is the comparison's doing)
mut="$tmp/mut.py"
sed 's/elif have != str(counts\[key\]):/elif False:/' "$script" > "$mut"
if cmp -s "$script" "$mut"; then fail "mutation not applied"; else
  out="$(run "$mut" --check --root "$d")"; rc=$?
  [[ $rc -eq 0 ]] && pass || fail "mutant still red on the stale fixture: rc=$rc $out"
  if [[ $rc -eq 0 ]]; then echo "MUTATION-RED: comparison-removed"; fi
fi

# 5 --write fixes it
run "$script" --write --root "$d" >/dev/null
out="$(chk "$d")"; rc=$?; [[ $rc -eq 0 ]] && grep -q 'counts:skills -->2' "$d/README.md" && pass || fail "write did not fix the stale region: rc=$rc $out"

# 6 the tree changes (a third module of a new kind): modules is stale, the new kind is counted
mkdir -p "$d/prod-new/modules/bk"; printf '{"id":"bk","unit_kind":"broker"}\n' > "$d/prod-new/modules/bk/module.json"
out="$(chk "$d")"; rc=$?
[[ $rc -eq 1 && "$out" == *"region 'modules' says '2', the tree says 3"* && "$out" == *"counts.json is stale"* ]] && pass || fail "new module not noticed: rc=$rc $out"
run "$script" --write --root "$d" >/dev/null
grep -q '"modules.broker": 1' "$d/docs/counts.json" && pass || fail "new kind missing from json"

# 7 a stale JSON alone is RED
d2="$tmp/b"; mk "$d2"; run "$script" --write --root "$d2" >/dev/null
printf '{}\n' > "$d2/docs/counts.json"
out="$(chk "$d2")"; rc=$?; [[ $rc -eq 1 && "$out" == *"counts.json is stale"* ]] && pass || fail "stale json not red: rc=$rc $out"

# 8 an unknown key is RED on check and refused on write
d3="$tmp/c"; mk "$d3"; run "$script" --write --root "$d3" >/dev/null
printf 'x <!-- counts:nope -->1<!-- /counts -->\n' >> "$d3/README.md"
out="$(chk "$d3")"; rc=$?; [[ $rc -eq 1 && "$out" == *"region 'nope' is not a computed count"* ]] && pass || fail "unknown key not red: rc=$rc $out"
out="$(run "$script" --write --root "$d3")"; rc=$?; [[ $rc -eq 1 && "$out" == *"region 'nope'"* ]] && pass || fail "write accepted an unknown key: rc=$rc $out"

# 9 a README with no region at all is RED, never a pass
d4="$tmp/d"; mk "$d4"; printf '# nothing here\n' > "$d4/README.md"
out="$(chk "$d4")"; rc=$?; [[ $rc -eq 1 && "$out" == *"no counts region"* ]] && pass || fail "regionless README passed: rc=$rc $out"

# 10 usage errors and an unreadable README are exit 2
run "$script" >/dev/null; [[ $? -eq 2 ]] && pass || fail "no mode was not rc 2"
run "$script" --check --bogus >/dev/null; [[ $? -eq 2 ]] && pass || fail "unknown flag was not rc 2"
run "$script" --check --root "$d" --readme "$tmp/missing.md" >/dev/null; [[ $? -eq 2 ]] && pass || fail "missing README was not rc 2"

(( bad == 0 )) || { echo "counts-selftest: $bad FAIL, $ok ok"; exit 1; }
echo "counts-selftest: $ok ok"
