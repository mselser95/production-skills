#!/usr/bin/env bash
# skill-audit-selftest.sh -- hermetic fixtures for scripts/skill-audit.py. One violation per rule must be RED, the
# clean tree GREEN, and a copy of the script with that rule switched off must go GREEN on the same fixture
# (proves the rule is what turns it red). Ends with "N ok".
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../skill-audit.py"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
ok=0 bad=0
today=2026-12-06
pass() { ok=$((ok + 1)); }
fail() { printf 'FAIL %s\n' "$1"; bad=$((bad + 1)); }
run() { python3 -I -B "$1" --root "$2" --ledger "${3:-$2/ledger.tsv}" --today "$today" 2>&1; }

mk() { # mk DIR : a clean two-skill, one-agent tree
  local d="$1"; mkdir -p "$d/prod-a/references" "$d/prod-b" "$d/agents" "$d/benchmarks" "$d/_shared"
  printf '%s\n' '---' 'name: prod-a' 'description: >' '  Audits widgets. Use when the user asks to audit a widget. Not for gadgets: prod-b.' '---' '# A' 'Read `references/r.md`.' > "$d/prod-a/SKILL.md"
  printf '# R\n' > "$d/prod-a/references/r.md"; echo ok > "$d/_shared/real.sh"; echo ok > "$d/_shared/opt.example.yaml"
  printf '%s\n' '---' 'name: prod-b' 'description: >' '  Builds gadgets. Use when the user asks to build a gadget. Not for widgets (prod-a).' '---' '# B' > "$d/prod-b/SKILL.md"
  printf '%s\n' '---' 'name: prod-x' 'description: Scouts things.' 'model: haiku' 'tools: Read, Grep' '---' 'body' > "$d/agents/prod-x.md"
  printf 'skills=(prod-a prod-b)\n' > "$d/install.sh"
  printf '# max-rows: 0\n' > "$d/ledger.tsv"
}
case_rule() { # case_rule RULE 'mutation shell snippet run with $d'
  local rule="$1" mut="$2" d="$tmp/$1" out
  mk "$d"; (cd "$d" && eval "$mut")
  out="$(run "$script" "$d")"; rc=$?
  if [[ $rc -eq 1 && "$out" == *"[$rule]"* ]]; then pass; else fail "$rule: expected rc1 with [$rule], rc=$rc"; fi
  local m="$tmp/mut-$rule.py"
  sed "s/\"$rule\"/\"_off\"/g" "$script" > "$m"
  if cmp -s "$script" "$m"; then fail "$rule: script mutation not applied"; return; fi
  out="$(run "$m" "$d")"; rc=$?
  _o=$ok
  if [[ "$out" != *"[$rule]"* ]]; then pass; else fail "$rule: still red with the rule switched off"; fi
  (( ok > _o )) && echo "MUTATION-RED: rule-off-$rule"
}

mk "$tmp/clean"
out="$(run "$script" "$tmp/clean")"; rc=$?
if [[ $rc -eq 0 && "$out" == *"skill(s) ok"* ]]; then pass; else fail "clean tree not green: rc=$rc $out"; fi

case_rule link-missing 'echo "See [x](references/x.md)" >> prod-a/SKILL.md'
case_rule orphan-ref 'echo hi > prod-a/references/orphan.md'
case_rule ref-depth 'mkdir -p prod-a/references/p/q; echo hi > prod-a/references/p/q/z.md; echo "references/p/ " >> prod-a/SKILL.md'
case_rule desc-xml 'sed -i.bak "s/Audits widgets\\./Audits <b>widgets<\/b>./" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule skill-nested 'mkdir -p grp/deep; cp prod-b/SKILL.md grp/deep/SKILL.md'
case_rule trigger-dup 'sed -i.bak "s/audit a widget/build a gadget/" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule desc-missing 'sed -i.bak "/description:/,/Use when/d" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule desc-len 'sed -i.bak "s/Audits widgets\\./Audits widgets. $(printf "x%.0s" $(seq 1 1100))/" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule desc-when 'sed -i.bak "s/ Use when the user asks to audit a widget\\.//" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule body-lines 'seq 1 520 >> prod-a/SKILL.md'
case_rule name-format 'sed -i.bak "s/^name: prod-a/name: Prod_A/" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule skill-md-missing 'rm prod-b/SKILL.md'
case_rule agent-field 'sed -i.bak "/^name:/d" agents/prod-x.md; rm agents/prod-x.md.bak'
case_rule agent-model 'sed -i.bak "s/model: haiku/model: gpt/" agents/prod-x.md; rm agents/prod-x.md.bak'
case_rule install-missing 'mkdir prod-c; cp prod-b/SKILL.md prod-c/SKILL.md; sed -i.bak "s/prod-b/prod-c/;s/gadget/sprocket/g" prod-c/SKILL.md; rm prod-c/SKILL.md.bak'
case_rule install-extra 'printf "skills=(prod-a prod-b prod-z)\n" > install.sh'
# agents/*.md lacking description (the task's third mutant, distinct from name)
d="$tmp/nodesc"; mk "$d"; sed -i.bak '/^description:/d' "$d/agents/prod-x.md"
out="$(run "$script" "$d")"; rc=$?
if [[ $rc -eq 1 && "$out" == *"[agent-field]"*"description"* ]]; then pass; else fail "agent without description not red"; fi

# negated cues are not WHEN cues; a BOM is not a missing description
d="$tmp/neg"; mk "$d"; sed -i.bak 's/ Use when the user asks to audit a widget\./ Do not trigger for gadgets./' "$d/prod-a/SKILL.md"
out="$(run "$script" "$d")"; [[ "$out" == *"[desc-when]"* ]] && pass || fail "negated trigger counted as a WHEN cue"
d="$tmp/bom"; mk "$d"; printf '\xef\xbb\xbf' | cat - "$d/prod-b/SKILL.md" > "$d/b.tmp"; mv "$d/b.tmp" "$d/prod-b/SKILL.md"
out="$(run "$script" "$d")"; rc=$?; [[ $rc -eq 0 ]] && pass || fail "BOM gave a false finding: $out"
# a reference reached only from install.sh is not an orphan
d="$tmp/inst"; mk "$d"; echo hi > "$d/prod-a/references/viainstall.md"; echo '# prod-a/references/viainstall.md' >> "$d/install.sh"
out="$(run "$script" "$d")"; [[ "$out" != *"[orphan-ref]"* ]] && pass || fail "install.sh mention not counted"

# ledger. Fixture: one orphan finding; LEDGER(owner, expires) writes the matching row under a pin of 1.
msg='not reachable from SKILL.md (directly or through references) nor named by install.sh or an agent'
row() { printf 'prod-a/references/orphan.md\torphan-ref\t%s\t%s\tkept on purpose\t%s\n' "${3:-$msg}" "$1" "$2"; }
case_ledger() { # case_ledger TAG CONTENT [extra-shell]
  local tag="$1" d="$tmp/L-$1" out m
  mk "$d"; echo hi > "$d/prod-a/references/orphan.md"; printf '%b' "$2" > "$d/ledger.tsv"
  [[ -n "${3:-}" ]] && (cd "$d" && eval "$3")
  out="$(run "$script" "$d")"; rc=$?
  if [[ $rc -eq 1 && "$out" == *"[$tag]"* ]]; then pass; else fail "$tag: expected rc1 with [$tag], rc=$rc $out"; fi
  m="$tmp/mutL-$tag.py"; sed "s/\"$tag\"/\"_off\"/g" "$script" > "$m"
  if cmp -s "$script" "$m"; then fail "$tag: mutation not applied"; return; fi
  _o=$ok
  out="$(run "$m" "$d")"; [[ "$out" != *"[$tag]"* ]] && pass || fail "$tag: still red with the check off"
  (( ok > _o )) && echo "MUTATION-RED: check-off-$tag"
}
good="# max-rows: 1\n$(row mselser 2027-01-01)\n"
d="$tmp/lgood"; mk "$d"; echo hi > "$d/prod-a/references/orphan.md"; printf '%b' "$good" > "$d/ledger.tsv"
out="$(run "$script" "$d")"; rc=$?; [[ $rc -eq 0 ]] && pass || fail "ledgered finding not accepted: $out"
# a SECOND finding of the same rule in the same file is not hidden by the first row
d="$tmp/lsecond"; mk "$d"; echo hi > "$d/prod-a/references/orphan.md"; printf '%b' "$good" > "$d/ledger.tsv"
echo hi > "$d/prod-a/references/orphan2.md"; sed -i.bak 's/max-rows: 1/max-rows: 2/' "$d/ledger.tsv"
out="$(run "$script" "$d")"; [[ $? -eq 1 && "$out" == *"orphan2.md"* ]] && pass || fail "second finding hidden by a ledger row"
case_ledger ledger-expired "# max-rows: 1\n$(row mselser 2026-12-01)\n"
case_ledger ledger-stale "# max-rows: 2\n$(row mselser 2027-01-01)\n$(row mselser 2027-01-01 'some other message')\n"
case_ledger ledger-cols "# max-rows: 1\n$(row mselser 2027-01-01 | sed 's/kept on purpose/ /')\n"
case_ledger ledger-owner "# max-rows: 1\n$(row unassigned 2027-01-01)\n"
case_ledger ledger-date "# max-rows: 1\n$(row mselser 2027-13-45)\n"
case_ledger ledger-horizon "# max-rows: 1\n$(row mselser 2099-01-01)\n"
case_ledger ledger-max "# max-rows: 0\n$(row mselser 2027-01-01)\n"
case_ledger ledger-max "$(row mselser 2027-01-01)\n"
# reachability is a WALK from SKILL.md: a 2-cycle of orphans is red, a chain from SKILL.md is green
d="$tmp/cycle"; mk "$d"; echo "see b.md" > "$d/prod-a/references/a.md"; echo "see a.md" > "$d/prod-a/references/b.md"
out="$(run "$script" "$d")"; [[ "$out" == *"references/a.md [orphan-ref]"* && "$out" == *"references/b.md [orphan-ref]"* ]] && pass || fail "2-cycle of orphans not red for both: $out"
d="$tmp/chain"; mk "$d"; echo "see c1.md" >> "$d/prod-a/references/r.md"; echo "see c2.md" > "$d/prod-a/references/c1.md"; echo x > "$d/prod-a/references/c2.md"
out="$(run "$script" "$d")"; [[ $? -eq 0 ]] && pass || fail "chain SKILL.md -> r -> c1 -> c2 not green: $out"
# an agent naming ANOTHER skill's file does not clear this skill's orphan; naming this skill's own path does
d="$tmp/xskill"; mk "$d"; echo hi > "$d/prod-a/references/dispatch.md"; echo "read prod-q/references/dispatch.md" >> "$d/agents/prod-x.md"
out="$(run "$script" "$d")"; [[ "$out" == *"prod-a/references/dispatch.md [orphan-ref]"* ]] && pass || fail "cross-skill mention cleared an orphan"
echo "read prod-a/references/dispatch.md" >> "$d/agents/prod-x.md"
out="$(run "$script" "$d")"; [[ "$out" != *"[orphan-ref]"* ]] && pass || fail "own-path agent mention did not clear"
# a bare word 'trigger' is not a when-cue
d="$tmp/trigword"; mk "$d"; sed -i.bak 's/ Use when the user asks to audit a widget\./ Not for trigger happy people./' "$d/prod-a/SKILL.md"
out="$(run "$script" "$d")"; [[ "$out" == *"[desc-when]"* ]] && pass || fail "'trigger happy' counted as a when-cue"
# expiry horizon boundary computed from today: +90 green, +91 red; MAX_DAYS 90->900 must flip +91
d="$tmp/hz"; mk "$d"; echo hi > "$d/prod-a/references/orphan.md"
e90="$(python3 -I -B -c "import datetime as d;print(d.date.fromisoformat('$today')+d.timedelta(days=90))")"
e91="$(python3 -I -B -c "import datetime as d;print(d.date.fromisoformat('$today')+d.timedelta(days=91))")"
printf '# max-rows: 1\n%s\n' "$(row mselser "$e90")" > "$d/ledger.tsv"; out="$(run "$script" "$d")"; [[ $? -eq 0 ]] && pass || fail "+90 days not green: $out"
printf '# max-rows: 1\n%s\n' "$(row mselser "$e91")" > "$d/ledger.tsv"; out="$(run "$script" "$d")"; [[ "$out" == *"[ledger-horizon]"* ]] && pass || fail "+91 days not red"
sed 's/500, 90$/500, 900/' "$script" > "$tmp/mut-days.py"
cmp -s "$script" "$tmp/mut-days.py" && fail "MAX_DAYS mutation not applied"
_o=$ok
out="$(run "$tmp/mut-days.py" "$d")"; [[ "$out" != *"[ledger-horizon]"* ]] && pass || fail "MAX_DAYS 900 still red at +91"
(( ok > _o )) && echo "MUTATION-RED: max-days-900"
# desc-no-exclusion / stale-path. The neuter disables the rule's LOGIC (predicate forced to pass), not its id.
case_logic() { # case_logic RULE 'fixture mutation' 'sed expr for a copy of the script'
  local rule="$1" mut="$2" sedx="$3" d="$tmp/lg-$1" out m="$tmp/lgmut-$1.py"
  mk "$d"; (cd "$d" && eval "$mut")
  out="$(run "$script" "$d")"; rc=$?
  if [[ $rc -eq 1 && "$out" == *"[$rule]"* ]]; then pass; else fail "$rule: expected rc1 with [$rule], rc=$rc $out"; fi
  sed "$sedx" "$script" > "$m"
  if cmp -s "$script" "$m"; then fail "$rule: logic mutation not applied"; return; fi
  _o=$ok
  out="$(run "$m" "$d")"; if [[ "$out" != *"[$rule]"* ]]; then pass; else fail "$rule: still red with its logic disabled"; fi
  (( ok > _o )) && echo "MUTATION-RED: logic-off-$rule"
}
case_logic desc-no-exclusion 'sed -i.bak "s/ Not for gadgets: prod-b\\.//" prod-a/SKILL.md; rm prod-a/SKILL.md.bak' 's/^    return handoff or clause$/    return True/'
case_logic stale-path 'echo "Run \`_shared/gone.sh\`." >> prod-a/SKILL.md' 's/if not os.path.exists(full) and not os.path.exists(stem + ".example" + ext):/if False:/'
ex() { # ex TAG SED-EXPR : prod-a SKILL.md edited; sets out and rc
  local d="$tmp/$1"; mk "$d"; sed -i.bak "$2" "$d/prod-a/SKILL.md"; rm "$d/prod-a/SKILL.md.bak"; out="$(run "$script" "$d")"; rc=$?
}
# junk "exclusions" and a hand-off to a skill that does not exist are red
n=0
for junk in 'Not for the faint of heart.' 'Remember not to skip.' 'Not when tired.' 'Do not use tabs.' 'Gadgets: prod-zzz.'; do
  n=$((n + 1)); ex "junk$n" "s/Not for gadgets: prod-b\\./$junk/"
  [[ $rc -eq 1 && "$out" == *"prod-a/SKILL.md [desc-no-exclusion]"* ]] && pass || fail "junk exclusion accepted ($junk): $out"
done
# genuine forms are green
n=0
for form in 'Use prod-b instead.' 'Gadgets (prod-b).' 'Not meant for live debugging.' 'Gadgets -> prod-b.' 'Do not use when idle at night.'; do
  n=$((n + 1)); ex "genuine$n" "s/Not for gadgets: prod-b\\./$form/"
  [[ $rc -eq 0 ]] && pass || fail "genuine exclusion rejected ($form): $out"
done
ex bare-never 's/ Not for gadgets: prod-b\./ Never forget widgets./'
[[ $rc -eq 1 && "$out" == *"[desc-no-exclusion]"* ]] && pass || fail "bare 'never' counted as an exclusion: $out"
ex handoff 's/Not for gadgets: prod-b\./Gadgets: prod-b./'
[[ $rc -eq 0 ]] && pass || fail "hand-off 'X: prod-other' not accepted: $out"
ex selfhand 's/Not for gadgets: prod-b\./Gadgets: prod-a./'
[[ $rc -eq 1 && "$out" == *"[desc-no-exclusion]"* ]] && pass || fail "hand-off to itself accepted: $out"
# stale-path: reference file, _shared, a renamed/deleted skill's namespace, a token wrapped across a line break
d="$tmp/stale-ref"; mk "$d"; echo 'See `references/gone.md` and `prod-b/references/nope.md`.' >> "$d/prod-a/references/r.md"
out="$(run "$script" "$d")"
[[ "$out" == *"prod-a/references/r.md [stale-path]"*"references/gone.md"* && "$out" == *"prod-b/references/nope.md"* ]] && pass || fail "stale path in a reference file not red for both forms: $out"
d="$tmp/stale-x"; mk "$d"; echo 'See `_shared/gone.sh`.' >> "$d/prod-a/SKILL.md"; out="$(run "$script" "$d")"
[[ "$out" == *"prod-a/SKILL.md [stale-path]"*"_shared/gone.sh"* ]] && pass || fail "stale _shared path not named: $out"
d="$tmp/stale-old"; mk "$d"; echo 'See `prod-old/references/x.md`.' >> "$d/prod-a/SKILL.md"; out="$(run "$script" "$d")"
[[ "$out" == *"[stale-path]"*"prod-old/references/x.md"* ]] && pass || fail "path into a deleted skill not red: $out"
d="$tmp/stale-wrap"; mk "$d"; printf 'See `_shared/\n  gone.sh` now.\n' >> "$d/prod-a/SKILL.md"; out="$(run "$script" "$d")"
[[ "$out" == *"[stale-path]"*"_shared/gone.sh"* ]] && pass || fail "wrapped token not seen: $out"
# only the DIRECT OBJECT of a generating verb is skipped, never the rest of the line
n=0
for pair in 'The probe writes `_shared/out.json`.|0' '`_shared/out.json` (generated).|0' 'It writes `_shared/out.json` and reads `_shared/gone.sh`.|1' 'The output lists `_shared/gone.sh`.|1'; do
  n=$((n + 1)); d="$tmp/vobj$n"; mk "$d"; printf '%s\n' "${pair%|*}" >> "$d/prod-a/SKILL.md"; out="$(run "$script" "$d")"; rc=$?
  [[ $rc -eq ${pair##*|} ]] && pass || fail "verb-object skip wrong (${pair%|*}) rc=$rc: $out"
done
# not a repo path, or exists: must stay green. scripts/ EXISTS in the fixture, so scripts/verify-standard.sh would be red if in scope.
i=0
while IFS= read -r line; do
  i=$((i + 1)); d="$tmp/nowolf$i"; mk "$d"; mkdir "$d/scripts"; printf '%s\n' "$line" >> "$d/prod-a/SKILL.md"; out="$(run "$script" "$d")"; rc=$?
  [[ $rc -eq 0 ]] && pass || fail "non-path cried wolf ($line): $out"
done <<'EOT'
Use `_shared/<name>.sh` here.
Use `_shared/*.sh` here.
Use `_shared/$VAR/x.sh` here.
Target repo: `scripts/verify-standard.sh`, `internal/x/y.go`, `cmd/api/main.go`, `production.yaml`.
See `https://example.com/a/b`.
Copy `_shared/opt.yaml` from the example.
Read `_shared/real.sh:12` and `prod-b/SKILL.md#top`.
EOT
d="$tmp/scope"; mk "$d"; mkdir "$d/scripts"; echo 'Target: `scripts/verify-standard.sh`.' >> "$d/prod-a/SKILL.md"
sed 's/^NS_RE = re.compile(r"^(?:prod-/NS_RE = re.compile(r"^(?:scripts|prod-/' "$script" > "$tmp/mut-scope.py"
cmp -s "$script" "$tmp/mut-scope.py" && fail "scope mutation not applied"
_o=$ok
out="$(run "$tmp/mut-scope.py" "$d")"; [[ "$out" == *"[stale-path]"*"scripts/verify-standard.sh"* ]] && pass || fail "target-repo case not discriminating: $out"
(( ok > _o )) && echo "MUTATION-RED: scope-ns-re-widened"
# B41 rules. name-dir / name-hyphen / desc-voice / desc-time / trigger-overlap are RED (rc 1); the advisory ones
# (trigger-overlap-warn, body-budget, body-time) print a WARN line and keep rc 0. Each: RED mutation, rule switched off
# via case_rule/case_warn, plus green controls for the honest variants.
sa() { sed -i.bak "$2" "$1/prod-a/SKILL.md"; rm "$1/prod-a/SKILL.md.bak"; }
sb() { sed -i.bak "$2" "$1/prod-b/SKILL.md"; rm "$1/prod-b/SKILL.md.bak"; }
case_rule name-dir 'sed -i.bak "s/^name: prod-a/name: prod-q/" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule name-dir 'sed -i.bak "/^name:/d" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule name-hyphen 'sed -i.bak "s/^name: prod-a/name: prod-a-/" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule name-hyphen 'sed -i.bak "s/^name: prod-a/name: prod--a/" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule name-hyphen 'sed -i.bak "s/^name: prod-a/name: -prod-a/" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule desc-voice 'sed -i.bak "s/Audits widgets\\./I audit widgets for you./" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule desc-voice 'sed -i.bak "s/Audits widgets\\./Audits your widgets./" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule desc-time 'sed -i.bak "s/Audits widgets\\./Audits widgets (new in 2026)./" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
case_rule desc-time 'sed -i.bak "s/Audits widgets\\./Audits widgets, currently only the red ones./" prod-a/SKILL.md; rm prod-a/SKILL.md.bak'
# green controls: a quoted user phrase may say "my"; words that merely CONTAIN a pronoun ("mystery", "user", "focus") are fine
d="$tmp/voice-ok"; mk "$d"; sa "$d" 's/Audits widgets\./Audits widgets; the mystery focus is the user. Trigger phrase "audit my widget"./'
out="$(run "$script" "$d")"; rc=$?; [[ $rc -eq 0 ]] && pass || fail "voice false positive (quoted 'my', mystery): $out"
d="$tmp/time-ok"; mk "$d"; sa "$d" 's/Audits widgets\./Audits widgets from the "2026 edition" report./'
out="$(run "$script" "$d")"; rc=$?; [[ $rc -eq 0 ]] && pass || fail "time false positive (year inside a quoted phrase): $out"
# trigger-overlap: same Use-when clause in two skills that never name each other is RED (>= 4 shared words, >= 0.6)
ov() { # ov TAG : prod-a and prod-b share one Use-when clause and name nothing of each other
  local d="$tmp/$1"; mk "$d"
  printf '%s\n' '---' 'name: prod-a' 'description: >' '  Audits widgets. Use when the user asks to inspect broken widget bearings quickly. Not for gadget builds.' '---' '# A' 'Read `references/r.md`.' > "$d/prod-a/SKILL.md"
  printf '%s\n' '---' 'name: prod-b' 'description: >' '  Builds gadgets. Use when the user asks to inspect broken widget bearings quickly. Not for widget repairs.' '---' '# B' > "$d/prod-b/SKILL.md"
}
cov() { # cov RULE TAG : run the fixture, require rule present; then the switched-off script must not show it
  local out rc m="$tmp/mut-$1-$2.py"
  out="$(run "$script" "$tmp/$2")"; rc=$?
  if [[ $rc -eq 1 && "$out" == *"[$1]"* ]]; then pass; else fail "$1/$2: expected rc1 with [$1], rc=$rc $out"; fi
  sed "s/\"$1\"/\"_off\"/g" "$script" > "$m"
  if cmp -s "$script" "$m"; then fail "$1/$2: mutation not applied"; return; fi
  _o=$ok
  out="$(run "$m" "$tmp/$2")"; [[ "$out" != *"[$1]"* ]] && pass || fail "$1/$2: still red with the rule off"
  (( ok > _o )) && echo "MUTATION-RED: rule-off-$1-$2"
}
ov ov-red; cov trigger-overlap ov-red
ov ov-xref; sb "$tmp/ov-xref" 's/Not for widget repairs\./Not for widget repairs (prod-a)./'
out="$(run "$script" "$tmp/ov-xref")"; [[ "$out" != *"[trigger-overlap]"* ]] && pass || fail "cross-referenced pair still red: $out"
out="$(run "$script" "$tmp/clean")"; [[ "$out" != *"[trigger-overlap"* ]] && pass || fail "disjoint triggers flagged"
# advisory rules: rc stays 0, WARN line printed, silent when the rule is off, and absent from the clean tree
warncase() { # warncase RULE TAG : fixture $tmp/TAG already built
  local out rc m="$tmp/mutw-$1-$2.py"
  out="$(run "$script" "$tmp/$2")"; rc=$?
  if [[ $rc -eq 0 && "$out" == *"WARN "*"[$1]"* ]]; then pass; else fail "$1/$2: expected rc0 with a WARN [$1], rc=$rc $out"; fi
  sed "s/\"$1\"/\"_off\"/g" "$script" > "$m"
  if cmp -s "$script" "$m"; then fail "$1/$2: mutation not applied"; return; fi
  _o=$ok
  out="$(run "$m" "$tmp/$2")"; [[ "$out" != *"[$1]"* ]] && pass || fail "$1/$2: still warns with the rule off"
  (( ok > _o )) && echo "MUTATION-RED: warn-off-$1-$2"
}
d="$tmp/w-ov"; mk "$d"; sb "$d" 's/Use when the user asks to build a gadget\. Not for widgets (prod-a)\./Use when the user asks to build a gadget or audit a widget schedule backlog. Not for widget repairs./'
sa "$d" 's/Not for gadgets: prod-b\./Not for gadget builds./'
warncase trigger-overlap-warn w-ov
d="$tmp/w-body"; mk "$d"; seq 1 410 >> "$d/prod-a/SKILL.md"; warncase body-budget w-body
d="$tmp/w-time"; mk "$d"; echo "This check was recently added." >> "$d/prod-a/SKILL.md"; warncase body-time w-time
d="$tmp/w-cite"; mk "$d"; echo "The method is from a 2014 paper and works currently." >> "$d/prod-a/SKILL.md"
out="$(run "$script" "$d")"; [[ "$out" != *"WARN"* ]] && pass || fail "a cited year or 'currently' in the body warned: $out"
out="$(run "$script" "$tmp/clean")"; [[ "$out" != *"WARN"* ]] && pass || fail "clean tree prints a WARN"
# reviewer round: quote forms, pronoun false reds, dated-number false reds, paraphrase overlap, unbalanced quote in the body
dfx() { # dfx TAG 'description sentence' : prod-a with that sentence added to its description; sets out and rc
  local d="$tmp/$1"; mk "$d"
  printf '%s\n' '---' 'name: prod-a' 'description: >' "  Audits widgets. $2 Use when the user asks to audit a widget. Not for gadgets: prod-b." '---' '# A' 'Read `references/r.md`.' > "$d/prod-a/SKILL.md"
  out="$(run "$script" "$d")"; rc=$?
}
n=0
while IFS= read -r line; do # GREEN: exempt quote forms and compounds that merely look like a pronoun or a date
  n=$((n + 1)); dfx "g$n" "$line"
  [[ $rc -eq 0 ]] && pass || fail "false red on honest text ($line): $out"
done <<'EOT'
Trigger phrase “fix my build” is exempt.
Trigger phrase ‘fix my build’ is exempt.
Trigger phrase 'fix my build' is exempt.
The token ``as of 2025`` is literal.
The token `as of 2025` is literal.
Handles I/O-bound work.
Covers the Phase I rollout.
Runs in the US-East region.
Listens on port 2049.
Keeps a 2048-entry cache.
Follows RFC 2119 keywords.
Follows ISO 8601 (from 1988).
Watches the currently-running jobs.
It is sorted by 2048 buckets.
It runs in 2048 shards.
It is split in 2000 rows.
It waits until 2030 ms.
EOT
n=0
while IFS= read -r line; do # RED: the real thing
  n=$((n + 1)); dfx "r$n" "$line"
  [[ $rc -eq 1 && "$out" == *"[desc-voice]"* ]] && pass || fail "voice not caught ($line): $out"
done <<'EOT'
I will check the widgets.
We review the widgets.
Fixes your repo.
It doesn't help; it's your tool.
It audits itself and myself.
It guards ourselves.
It trusts yourself.
It trusts yourselves.
EOT
n=0
while IFS= read -r line; do
  n=$((n + 1)); dfx "t$n" "$line"
  [[ $rc -eq 1 && "$out" == *"[desc-time]"* ]] && pass || fail "dated wording not caught ($line): $out"
done <<'EOT'
Valid as of 2025.
Supported since 2024.
Works with the format new in 2026.
Changed in 2025.
Released in May 2025.
Snapshot 2025-03 only.
Valid by 2027.
Valid in 2025.
Valid in 2025, the end.
Valid until 2026.
In 2025 skills changed.
It is currently supported.
EOT
# a lone quote swallows nothing across lines: the dated phrase on the next body line is still seen
d="$tmp/w-quote"; mk "$d"; printf '%s\n' 'He said "oops' 'This check was recently added.' >> "$d/prod-a/SKILL.md"; warncase body-time w-quote
# paraphrase: shared stems, no duplicated phrase -> trigger-overlap alone (and no trigger-dup)
d="$tmp/ov-para"; ov "ov-para"
sb "$d" 's/Use when the user asks to inspect broken widget bearings quickly\./Use when someone needs widget bearings inspected, broken ones, fast./'
cov trigger-overlap ov-para
out="$(run "$script" "$d")"; [[ "$out" != *"[trigger-dup]"* ]] && pass || fail "paraphrase fixture is also a trigger-dup: $out"
# stemming: plural and -ing/-e forms meet (candidates/candidate, generating/generate)
d="$tmp/ov-stem"; mk "$d"
printf '%s\n' '---' 'name: prod-a' 'description: >' '  Audits widgets. Use when generating candidates for rotation bearings. Not for gadget builds.' '---' '# A' 'Read `references/r.md`.' > "$d/prod-a/SKILL.md"
printf '%s\n' '---' 'name: prod-b' 'description: >' '  Builds gadgets. Use when generate candidate for rotating bearing. Not for widget repairs.' '---' '# B' > "$d/prod-b/SKILL.md"
out="$(run "$script" "$d")"; [[ "$out" == *"[trigger-overlap-warn]"*"candidat, generat"* ]] && pass || fail "plural/-ing forms not met by the stemmer: $out"
# a valid hyphenated multi-part name is clean
d="$tmp/name-ok"; mk "$d"; mkdir "$d/prod-c-d"
printf '%s\n' '---' 'name: prod-c-d' 'description: >' '  Polishes sprockets. Use when the user asks to polish a sprocket. Not for widget audits (prod-a).' '---' '# C' > "$d/prod-c-d/SKILL.md"
printf 'skills=(prod-a prod-b prod-c-d)\n' > "$d/install.sh"
out="$(run "$script" "$d")"; rc=$?; [[ $rc -eq 0 ]] && pass || fail "valid hyphenated name flagged: $out"
# empty tree is never a pass
mkdir "$tmp/empty"; run "$script" "$tmp/empty" >/dev/null; [[ $? -ne 0 ]] && pass || fail "empty tree passed"

(( bad == 0 )) || { echo "skill-audit-selftest: $bad FAIL, $ok ok"; exit 1; }
echo "skill-audit-selftest: $ok ok"
