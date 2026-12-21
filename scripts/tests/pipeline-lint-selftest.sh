#!/usr/bin/env bash
# pipeline-lint-selftest.sh -- scripts/pipeline-lint.py (gate `pipeline-graph`) on scratch fixture trees, and on the real graph:
#   the real _shared/pipeline.yaml is green (only its `known:` findings); a clean fixture is green; for each rule a fixture breaks it and
#   the lint goes RED naming the rule: a removed gate retry target, a missing or zero bound, an artifact nobody produces, one produced only
#   downstream, an unreachable stage, a dead end, a missing format, a missing skill, an undeclared reference, a missing / out-of-range /
#   dangling citation, a stale `known:`, a `known:` not listed in the notes; `known:` on a live finding keeps it green; a malformed file is exit 2.
#   MUTATIONS: for each rule a copy of the script with that rule's finding disabled passes the fixture that breaks it (the case is RED
#   because of the rule, not of anything else), and the clean fixture stays green under every mutant.
# One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the rule set is the hypothesis, fixtures are synthetic.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lint="$root/scripts/pipeline-lint.py"
T="$(mktemp -d "${TMPDIR:-/tmp}/pipelint.XXXXXX")"; trap 'rm -rf "$T"' EXIT
ok=0; bad=0
check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; ok=$((ok + 1)); else echo "FAIL $1 (want '$2', got '$3')"; bad=$((bad + 1)); fi; }
NOTES=notes/cycles/2026-12-16-pipeline-graph.md

mk() { # fresh clean fixture root $T/r
  rm -rf "$T/r"; mkdir -p "$T/r/_shared/formats" "$T/r/prod-x" "$T/r/notes/cycles"
  printf 'one\ntwo\nthree\nfour\n' > "$T/r/prod-x/SKILL.md"
  printf '# a\n' > "$T/r/_shared/formats/a.md"
  printf '{}\n' > "$T/r/_shared/formats/b.schema.json"
  printf '# notes\nF1 listed\n' > "$T/r/$NOTES"
  cat > "$T/r/_shared/pipeline.yaml" <<'YAML'
version: 1
external:
  - {id: seed}   # prod-x/SKILL.md:1
artifacts:
  - {id: doc, format: a}   # prod-x/SKILL.md:1-2
  - {id: sel, format: b}   # prod-x/SKILL.md:2
  - {id: late}   # prod-x/SKILL.md:3
stages:
  - {id: prod-x.one, skill: prod-x, entry: true, consumes: [seed], produces: [doc, sel], next: [prod-x.two]}   # prod-x/SKILL.md:1
  - {id: prod-x.two, skill: prod-x, consumes: [doc], consumes_optional: [sel], produces: [late], next: [prod-x.three]}   # prod-x/SKILL.md:2
  - {id: prod-x.three, skill: prod-x, consumes: [late], exit: true}   # prod-x/SKILL.md:3
gates:
  - {id: g, at: prod-x.two, retry: prod-x.one, max_iterations: 3}   # prod-x/SKILL.md:4
YAML
}
yaml() { echo "$T/r/_shared/pipeline.yaml"; }
sub() { python3 -I -B - "$(yaml)" "$1" "$2" <<'PY'
import sys
p, a, b = sys.argv[1:4]
s = open(p).read()
assert a in s, a
open(p, "w").write(s.replace(a, b, 1))
PY
}
run() { python3 -I -B "${SCRIPT:-$lint}" --root "$T/r" >"$T/o" 2>&1; echo $?; }
has() { grep -c -- "$1" "$T/o"; }
# red RULE LABEL: the fixture just built must exit 1 and name [RULE]
red() { local rc; rc=$(run); check "$2: exit 1" 1 "$rc"; check "$2: names [$1]" 1 "$(has "FAIL \[$1\]")"; }

mk; rc=$(python3 -I -B "$lint" --root "$root" >"$T/real" 2>&1; echo $?)
check "the real graph: exit 0" 0 "$rc"; check "the real graph: 0 findings" 1 "$(grep -c '^pipeline-lint: 0 finding' "$T/real")"
check "the real graph: every known F is a KNOWN line" 0 "$(grep -c '^KNOWN F' "$T/real")"

mk; check "clean fixture: exit 0" 0 "$(run)"
mk; sub 'retry: prod-x.one, ' ''; red gate-retry "gate with its retry target removed"
mk; sub 'retry: prod-x.one' 'retry: prod-x.nowhere'; red gate-retry "gate retrying a stage that does not exist"
mk; sub ', max_iterations: 3' ''; red gate-bound "gate with no bound"
mk; sub 'max_iterations: 3' 'max_iterations: 0'; red gate-bound "gate bounded by zero"
mk; sub 'max_iterations: 3' 'max_iterations: forever'; red gate-bound "gate bounded by a word"
mk; sub 'max_iterations: 3' 'max_iterations: human'; check "gate bounded by a human is green" 0 "$(run)"
mk; sub 'consumes: [doc]' 'consumes: [doc, late]'; sub 'produces: [late], ' ''; sub 'consumes: [late]' 'consumes: []'
  sub '  - {id: late}' '  - {id: late}
  - {id: ghost}'; sub 'consumes: [doc, late]' 'consumes: [doc, ghost]'; red consumes "an orphan artifact nobody produces"
mk; sub 'consumes: [doc]' 'consumes: [doc, late]'; sub 'next: [prod-x.two]' 'next: [prod-x.two]'; red consumes "an artifact produced only downstream"
mk; sub 'consumes: [seed]' 'consumes: [doc]'; red consumes "an entry stage consuming what only itself produces"
mk; sub 'next: [prod-x.three]' 'next: [prod-x.three], back: [prod-x.one]'; check "a back edge is a transition that carries no data: green" 0 "$(run)"
mk; sub 'next: [prod-x.three]' 'next: [prod-x.three], back: [prod-x.ghost]'; red refs "a back edge to an unknown stage"
mk; sub 'consumes: [doc]' 'consumes: [doc, late]'; sub 'next: [prod-x.three]' 'next: [prod-x.three], back: [prod-x.one]'; red consumes "a retry or back edge does not make a downstream artifact available"
mk; sub '  - {id: prod-x.three, skill: prod-x, consumes: [late], exit: true}   # prod-x/SKILL.md:3' '  - {id: prod-x.three, skill: prod-x, consumes: [late], exit: true}   # prod-x/SKILL.md:3
  - {id: prod-x.lost, skill: prod-x, exit: true}   # prod-x/SKILL.md:3'; red reachable "an unreachable stage"
mk; sub ', exit: true}' '}'; red dead-end "a stage that ends the chain without exit"
mk; sub '{id: doc, format: a}' '{id: doc, format: nope}'; red format-exists "a format with no file"
mk; sub '{id: sel, format: b}' '{id: sel, format: b2}'; red format-exists "a schema.json format that is not there"
mk; sub 'skill: prod-x, consumes: [late]' 'skill: prod-gone, consumes: [late]'; red skill-exists "a skill that is not a directory"
mk; sub 'next: [prod-x.three]' 'next: [prod-x.ghost]'; red refs "a transition to an unknown stage"
mk; sub 'produces: [doc, sel]' 'produces: [doc, sel, undeclared]'; red refs "an undeclared artifact"
mk; sub 'consumes: [seed], produces: [doc, sel], next: [prod-x.two]}   # prod-x/SKILL.md:1' 'consumes: [seed], produces: [doc, sel], next: [prod-x.two]}'; red cited "an entry with no citation"
mk; sub 'SKILL.md:4' 'SKILL.md:99'; red cited "a citation past the end of the file"
mk; sub 'SKILL.md:4' 'gone/SKILL.md:1'; red cited "a citation of a file that does not exist"
mk; sub '{id: late}   # prod-x/SKILL.md:3' '{id: late}   # prod-x/SKILL.md:3-2'; red cited "a reversed citation range"
mk; sub '{id: late}' '{id: late, known: "format-exists F1"}'; red known "a stale known (the rule does not fire)"
mk; sub '{id: doc, format: a}' '{id: doc, format: nope, known: "format-exists F1"}'; check "known on a live finding: exit 0" 0 "$(run)"; check "known on a live finding: printed as KNOWN" 1 "$(has '^KNOWN F1')"
mk; sub '{id: doc, format: a}' '{id: doc, format: nope, known: "format-exists F9"}'; red known "a known F-id missing from the notes"
mk; sub '{id: doc, format: a}' '{id: doc, format: nope, known: "gate-bound F1"}'; red format-exists "a known naming another rule does not excuse the finding"
mk; printf '  - {id: broken\n' >> "$(yaml)"; check "a malformed file: exit 2" 2 "$(run)"
mk; rm "$(yaml)"; check "no pipeline file: exit 2" 2 "$(run)"

# mutations: disable one rule's finding in a copy of the lint; the fixture that broke it must now pass
mut() { # RULE LABEL SUBST-CMD... : build the mutant, then the caller's fixture is run through it
  python3 -I -B - "$lint" "$T/mutant.py" "$1" <<'PY'
import sys
src, dst, rule = sys.argv[1:4]
s = open(src).read()
import re
pat = re.compile(r'\badd[k]?\("%s",' % re.escape(rule))
assert pat.search(s), rule
open(dst, "w").write(pat.sub('(lambda *a: None)("%s",' % rule, s))
PY
}
pass() { local rc; SCRIPT="$T/mutant.py" rc=$(run); check "$2: with rule [$1] disabled the broken fixture passes (the case is RED because of it)" 0 "$rc"; }
b0=$bad
mk; mut gate-retry; sub 'retry: prod-x.one, ' ''; pass gate-retry "removed retry target"
[[ $bad -eq $b0 ]] && echo "MUTATION-RED: gate-retry"
b0=$bad
mk; mut gate-bound; sub ', max_iterations: 3' ''; pass gate-bound "removed bound"
[[ $bad -eq $b0 ]] && echo "MUTATION-RED: gate-bound"
b0=$bad
mk; mut consumes; sub 'consumes: [doc]' 'consumes: [doc, late]'; pass consumes "artifact produced only downstream"
[[ $bad -eq $b0 ]] && echo "MUTATION-RED: consumes"
b0=$bad
mk; mut reachable; sub '  - {id: prod-x.three, skill: prod-x, consumes: [late], exit: true}   # prod-x/SKILL.md:3' '  - {id: prod-x.three, skill: prod-x, consumes: [late], exit: true}   # prod-x/SKILL.md:3
  - {id: prod-x.lost, skill: prod-x, exit: true}   # prod-x/SKILL.md:3'; pass reachable "unreachable stage"
[[ $bad -eq $b0 ]] && echo "MUTATION-RED: reachable"
b0=$bad
mk; mut dead-end; sub ', exit: true}' '}'; pass dead-end "dead end"
[[ $bad -eq $b0 ]] && echo "MUTATION-RED: dead-end"
b0=$bad
mk; mut format-exists; sub '{id: doc, format: a}' '{id: doc, format: nope}'; pass format-exists "missing format"
[[ $bad -eq $b0 ]] && echo "MUTATION-RED: format-exists"
b0=$bad
mk; mut skill-exists; sub 'skill: prod-x, consumes: [late]' 'skill: prod-gone, consumes: [late]'; pass skill-exists "missing skill"
[[ $bad -eq $b0 ]] && echo "MUTATION-RED: skill-exists"
b0=$bad
mk; mut refs; sub 'produces: [doc, sel]' 'produces: [doc, sel, undeclared]'; pass refs "undeclared artifact"
[[ $bad -eq $b0 ]] && echo "MUTATION-RED: refs"
b0=$bad
mk; mut cited; sub 'SKILL.md:4' 'SKILL.md:99'; pass cited "bad citation"
[[ $bad -eq $b0 ]] && echo "MUTATION-RED: cited"
b0=$bad
mk; mut known; sub '{id: late}' '{id: late, known: "format-exists F1"}'; pass known "stale known"
[[ $bad -eq $b0 ]] && echo "MUTATION-RED: known"
for r in gate-retry gate-bound consumes reachable dead-end format-exists skill-exists refs cited known; do
  mk; mut "$r"; check "clean fixture stays green under the [$r] mutant" 0 "$(SCRIPT="$T/mutant.py" run)"
done

echo "$ok ok, $bad failed"
[[ "$bad" -eq 0 ]]
