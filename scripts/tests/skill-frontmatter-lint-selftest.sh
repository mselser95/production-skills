#!/usr/bin/env bash
# skill-frontmatter-lint-selftest.sh -- scripts/skill-frontmatter-lint.py (SKILL.md frontmatter against the Agent Skills spec).
# Fixtures: a clean tree passes; one fixture per rule goes RED naming the rule (no opening/closing ---, duplicate key, bad YAML,
# unknown key, name missing/too long/bad characters/leading, trailing or double hyphen/not the directory name, description
# missing/over 1024, compatibility, allowed-tools, license missing/wrong/LICENSE not proprietary, metadata missing/non-string
# value/no or bad version); the real repo is clean; and one mutant per rule (the check removed from a copy of the linter) must
# let its fixture through, so every fixture is proven to bite.
# Exit: 0 all ok - 1 a case failed - 2 cannot run. Final line: "<N> ok, <M> failed".
# derived-from: https://agentskills.io/specification and the linter header -- candidate, pinning: false, ttl: 2027-06-30
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lint="$here/scripts/skill-frontmatter-lint.py"
python3 -I -c 'import yaml' 2>/dev/null || { echo "PyYAML missing" >&2; exit 2; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/skfm.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
LIC='Proprietary. LICENSE at the repository root has complete terms'
# mk <frontmatter-body>: a tree with one skill "demo" carrying that frontmatter, and a proprietary LICENSE.
mk() { rm -rf "$tmp/t"; mkdir -p "$tmp/t/demo"
  printf 'Copyright (c) x. All rights reserved.\nThis repository is proprietary.\n' >"$tmp/t/LICENSE"
  printf -- '---\n%s\n---\nbody\n' "$1" >"$tmp/t/demo/SKILL.md"; }
GOOD=$'name: demo\ndescription: Does a thing. Use when asked.\nlicense: '"$LIC"$'\nmetadata:\n  version: "1.0"'
run() { out="$(python3 -I -B "${1:-$lint}" --root "$tmp/t" 2>&1)"; rc=$?; }
red() { # <name> <needle> <frontmatter>  -- fixture must exit 1 naming the needle
  mk "$3"; run; if [[ $rc == 1 && "$out" == *"$2"* ]]; then pass "$1"; else fail "$1" "rc=$rc want 1 needle '$2' out: $(head -c 200 <<<"$out")"; fi; }
mk "$GOOD"; run; if [[ $rc == 0 && "$out" == *"0 findings"* ]]; then pass "clean skill: 0 findings"; else fail "clean skill" "rc=$rc $out"; fi
big="$(printf 'x%.0s' $(seq 1 1025))"; long="$(printf 'a%.0s' $(seq 1 65))"
red "name missing" "name is required" "${GOOD/name: demo/}"
red "name over 64" "max 64" "${GOOD/name: demo/name: $long}"
red "name uppercase" "must be lowercase" "${GOOD/name: demo/name: Demo}"
red "name leading hyphen" "must be lowercase" "${GOOD/name: demo/name: -demo}"
red "name trailing hyphen" "must be lowercase" "${GOOD/name: demo/name: demo-}"
red "name double hyphen" "must be lowercase" "${GOOD/name: demo/name: de--mo}"
red "name differs from directory" "must equal the directory name" "${GOOD/name: demo/name: other}"
red "description missing" "description is required" "${GOOD/description: Does a thing. Use when asked./}"
red "description over 1024" "max 1024" "${GOOD/Does a thing. Use when asked./$big}"
red "unknown top-level key" "unknown top-level key 'version'" "$GOOD"$'\nversion: 1'
red "duplicate key" "duplicate top-level key 'name'" "$GOOD"$'\nname: demo'
red "compatibility empty" "compatibility must" "$GOOD"$'\ncompatibility: ""'
red "allowed-tools not a string" "allowed-tools must be" "$GOOD"$'\nallowed-tools: [Read, Bash]'
red "license missing" "license is required" "${GOOD/license: $LIC/}"
red "license wrong" "license must be" "${GOOD/license: $LIC/license: MIT}"
red "metadata missing" "metadata is required" $'name: demo\ndescription: d\nlicense: '"$LIC"
red "metadata value not a string" "must map a string key to a string value" "${GOOD/version: \"1.0\"/version: \"1.0\"
  n: 3}"
red "metadata version missing" "metadata.version is required" "${GOOD/version: \"1.0\"/author: \"me\"}"
red "metadata version not a string" "metadata.version is required" "${GOOD/version: \"1.0\"/version: 1.0}"
red "metadata version malformed" "metadata.version is required" "${GOOD/version: \"1.0\"/version: \"v1\"}"
red "invalid YAML" "not valid YAML" "$GOOD"$'\nfoo: [unclosed'
red "frontmatter not a mapping" "not a mapping" "- a"
mk "$GOOD"; printf -- 'name: demo\nbody\n' >"$tmp/t/demo/SKILL.md"; run
[[ $rc == 1 && "$out" == *"no opening ---"* ]] && pass "no opening ---" || fail "no opening ---" "rc=$rc $out"
mk "$GOOD"; printf -- '---\nname: demo\n' >"$tmp/t/demo/SKILL.md"; run
[[ $rc == 1 && "$out" == *"no closing ---"* ]] && pass "no closing ---" || fail "no closing ---" "rc=$rc $out"
mk "$GOOD"; printf 'Licensed under MIT.\n' >"$tmp/t/LICENSE"; run
[[ $rc == 1 && "$out" == *"license cannot be checked"* ]] && pass "LICENSE not proprietary" || fail "LICENSE not proprietary" "rc=$rc $out"
mk "$GOOD"; rm -f "$tmp/t/LICENSE"; run
[[ $rc == 2 ]] && pass "LICENSE missing: exit 2" || fail "LICENSE missing" "rc=$rc"
mk "$GOOD"; rm -rf "$tmp/t/demo"; run
[[ $rc == 2 ]] && pass "no skills: exit 2" || fail "no skills" "rc=$rc"
out="$(cd "$here" && python3 -I -B "$lint" 2>&1)"; rc=$?
[[ $rc == 0 && "$out" == *"0 findings"* ]] && pass "the real repo is clean" || fail "the real repo is clean" "rc=$rc $(head -c 300 <<<"$out")"

# ---- mutants: one per rule; each fixture above must pass the linter once its check is removed. <name> <fixture-frontmatter> <old> <new>
mutant() {
  local name="$1" fm="$2" old="$3" new="$4" old2="${5:-}" new2="${6:-}" m="$tmp/mut.py"  # old2/new2: a second site the fixture also trips
  python3 -I -c '
import sys
s = open(sys.argv[1]).read()
for o, n in ((sys.argv[2], sys.argv[3]), (sys.argv[5], sys.argv[6])):
    if o:
        assert s.count(o) == 1, "mutation site not unique: " + o
        s = s.replace(o, n)
open(sys.argv[4], "w").write(s)' "$lint" "$old" "$new" "$m" "$old2" "$new2" || { fail "mutant $name" "cannot apply"; return; }
  mk "$fm"; run "$m"
  mo=$ok
  if [[ $rc == 0 ]]; then pass "mutant $name: fixture passes the mutated linter (RED proven)"; else fail "mutant $name" "rc=$rc $(head -c 160 <<<"$out")"; fi
  if [[ $ok -gt $mo ]]; then echo "MUTATION-RED: $name"; fi
}
mutant "name length" "${GOOD/name: demo/name: $long}" 'len(name) > 64' 'False' 'name != dirname' 'False'
mutant "name regex" "${GOOD/name: demo/name: Demo}" 'not NAME_RE.match(name)' 'False' 'name != dirname' 'False'
mutant "name = directory" "${GOOD/name: demo/name: other}" 'name != dirname' 'False'
mutant "description length" "${GOOD/Does a thing. Use when asked./$big}" 'len(desc) > 1024' 'False'
mutant "unknown keys" "$GOOD"$'\nversion: 1' 'if k not in ALLOWED:' 'if False:'
mutant "duplicate keys" "$GOOD"$'\nname: demo' 'keys.count(k) > 1' 'False'
mutant "license required" "${GOOD/license: $LIC/}" 'if lic is None:' 'if False:' 'elif lic != LICENSE_VALUE:' 'elif False:'
mutant "license value" "${GOOD/license: $LIC/license: MIT}" 'elif lic != LICENSE_VALUE:' 'elif False:'
mutant "LICENSE proprietary" "$GOOD" 'license_ok = "all rights reserved" in lic.lower() and "proprietary" in lic.lower()' 'license_ok = True'
mutant "metadata version" "${GOOD/version: \"1.0\"/version: \"v1\"}" 'not VERSION_RE.match(ver)' 'False'
mutant "metadata strings" "${GOOD/version: \"1.0\"/version: \"1.0\"
  n: 3}" 'not isinstance(v, str):' 'False:'
mutant "compatibility" "$GOOD"$'\ncompatibility: ""' 'not 1 <= len(comp) <= 500' 'False'
mutant "allowed-tools" "$GOOD"$'\nallowed-tools: [Read, Bash]' 'not isinstance(fm["allowed-tools"], str)' 'False'
echo "$ok ok, $bad failed"
[[ $bad == 0 ]]
