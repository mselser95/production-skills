#!/usr/bin/env bash
# doc-templates-selftest.sh -- scripts/doc-template-check.py against the real blank templates (must be red), the same
# templates filled in (must be green), and one RED fixture per rule; then neuter mutations of the checker (applied, compiling, red fixture
# now green, unmutated checker red).
# Hermetic (private temp dir, no network). Optional $1 = another copy of the checker. Final line "<N> ok" or "<M> failed".
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
chk="${1:-$here/scripts/doc-template-check.py}"
tpl="$here/_shared/templates"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
run() { python3 -I -B "$chk" "$@" 2>&1; }
note() { if [ "$1" = ok ]; then ok=$((ok+1)); else bad=$((bad+1)); echo "FAIL $2"; fi; }
# red NAME WANT ARGS...: rc 1, WANT in output
red() { local n="$1" w="$2" o rc; shift 2; o="$(run "$@")"; rc=$?
  if [ $rc -eq 1 ] && grep -qF -- "$w" <<<"$o"; then note ok; else note bad "$n (rc=$rc want '$w')"; fi; }
# rc2 NAME ARGS...: usage error, rc exactly 2
rc2() { local n="$1" rc; shift; run "$@" >/dev/null; rc=$?; if [ $rc -eq 2 ]; then note ok; else note bad "$n (rc=$rc want 2)"; fi; }
green() { local n="$1" o rc; shift; o="$(run "$@")"; rc=$?
  if [ $rc -eq 0 ] && grep -q 'file(s) ok$' <<<"$o"; then note ok; else note bad "$n (rc=$rc)"; fi; }
# fill SRC DST: every {{...}} (multi-line too) becomes "filled text"; the ADR status line gets a real value
fill() { python3 -I -B -c '
import re,sys
t=open(sys.argv[1]).read()
t=re.sub(r"(?m)^Status: \{\{.*?\}\}", "Status: accepted", t, flags=re.S)
t=re.sub(r"(?m)^(Supersedes|Superseded by):.*\n", "", t)
t=re.sub(r"R\{\{0-4\}\}", "R2", t)
open(sys.argv[2],"w").write(re.sub(r"\{\{.*?\}\}", "filled text", t, flags=re.S))' "$1" "$2"; }
mkdir -p "$tmp/g"
fill "$tpl/adr/0000-template.md" "$tmp/g/0001-use-x.md"
fill "$tpl/pull_request_template.md" "$tmp/g/pr.md"
fill "$tpl/alert-runbook.md" "$tmp/g/RUNBOOK.md"
cat >> "$tmp/g/RUNBOOK.md" <<'RB'

## SecondAlert

### What fired
x
### Impact
x
### First three checks
x
### Mitigation
x
### Rollback
x
### Escalation
x
### How to prove it is fixed
x
RB
cat > "$tmp/g/a.rules.yml" <<'Y'
groups:
  - name: g
    rules:
      - alert: filled text
        expr: up == 0
        annotations:
          runbook: "svc/RUNBOOK.md#filled-text"
      - alert: SecondAlert
        expr: up == 0
        annotations:
          runbook: "svc/RUNBOOK.md#secondalert"
Y

# the blank templates are unfilled by definition: red
red blank-adr "placeholder" adr "$tpl/adr/0000-template.md"
red blank-pr "placeholder" pr "$tpl/pull_request_template.md"
red blank-runbook "placeholder" runbook "$tpl/alert-runbook.md"
# the same templates filled: green (proves the real forms carry every required section)
green filled-adr adr "$tmp/g/0001-use-x.md"
green filled-pr pr "$tmp/g/pr.md"
green filled-runbook runbook "$tmp/g/RUNBOOK.md"
green alerts-linked alerts "$tmp/g/a.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
# one red per rule
mut() { local n="$1" src="$2" expr="$3"; mkdir -p "$tmp/$n"; cp "$src" "$tmp/$n/$(basename "$src")"; sed -i.bak "$expr" "$tmp/$n/$(basename "$src")"; rm -f "$tmp/$n/"*.bak
  if cmp -s "$src" "$tmp/$n/$(basename "$src")"; then note bad "$n: mutation not applied"; fi; }
mut ph-adr "$tmp/g/0001-use-x.md" 's/^We will.*$/{{unfilled}}/; s/filled text/filled text {{x}}/'
red placeholder-inline "placeholder: unfilled '{{x}}'" adr "$tmp/ph-adr/0001-use-x.md"
printf 'TODO: fill\n' >> "$tmp/ph-adr/0001-use-x.md"
red placeholder-todo "unfilled 'TODO" adr "$tmp/ph-adr/0001-use-x.md"
mut pr-no-notval "$tmp/g/pr.md" 's/^## Not validated$/## Whatever/'
red pr-missing-section "missing 'Not validated'" pr "$tmp/pr-no-notval/pr.md"
mkdir -p "$tmp/pr-empty"; python3 -I -B -c '
import re,sys
t=open(sys.argv[1]).read(); open(sys.argv[2],"w").write(re.sub(r"(## Rollback\n).*?(\n## Operations)", r"\1\2", t, flags=re.S))' "$tmp/g/pr.md" "$tmp/pr-empty/pr.md"
red pr-empty-section "'Rollback' is empty" pr "$tmp/pr-empty/pr.md"
mut adr-no-reversal "$tmp/g/0001-use-x.md" 's/^## Reversal trigger$/## Later/'
red adr-missing-section "missing 'Reversal trigger'" adr "$tmp/adr-no-reversal/0001-use-x.md"
mut adr-badstatus "$tmp/g/0001-use-x.md" 's/^Status: accepted/Status: approved/'
red adr-status "adr-status" adr "$tmp/adr-badstatus/0001-use-x.md"
mut adr-super "$tmp/g/0001-use-x.md" 's/^Status: accepted/Status: superseded/'
mkdir -p "$tmp/super-dangling"; cp "$tmp/adr-super/0001-use-x.md" "$tmp/super-dangling/0001-use-x.md"
red adr-supersede-dangling "adr-supersede" adr "$tmp/super-dangling/0001-use-x.md"
printf 'Superseded by: ADR-0002\n' >> "$tmp/adr-super/0001-use-x.md"
green adr-supersede-linked adr "$tmp/adr-super/0001-use-x.md"
mkdir -p "$tmp/badname"; cp "$tmp/g/0001-use-x.md" "$tmp/badname/adr-1.md"
red adr-name "adr-name" adr "$tmp/badname/adr-1.md"
mkdir -p "$tmp/rb-no-rollback"; awk '/^### Rollback$/ && !d {print "### Undo"; d=1; next} {print}' "$tmp/g/RUNBOOK.md" > "$tmp/rb-no-rollback/RUNBOOK.md"
red runbook-entry "missing 'Rollback'" runbook "$tmp/rb-no-rollback/RUNBOOK.md"
mkdir -p "$tmp/rb-none"; printf '# Runbook\n' > "$tmp/rb-none/RUNBOOK.md"
red runbook-no-entry "no level-two alert entry" runbook "$tmp/rb-none/RUNBOOK.md"
mut al-no-link "$tmp/g/a.rules.yml" '/svc\/RUNBOOK.md#secondalert/d'
sed -i.bak '/^          runbook: *$/d;' "$tmp/al-no-link/a.rules.yml"; rm -f "$tmp/al-no-link/"*.bak
red alert-no-annotation "SecondAlert has no runbook annotation" alerts "$tmp/al-no-link/a.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
mut al-bad-anchor "$tmp/g/a.rules.yml" 's/#secondalert/#renamed/'
red alert-bad-anchor "does not resolve" alerts "$tmp/al-bad-anchor/a.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
rc2 usage-error bogus
rc2 zero-files-adr adr
rc2 zero-files-alerts alerts --runbook "$tmp/g/RUNBOOK.md"
rc2 alerts-no-rules-no-runbook alerts
red missing-file "unreadable" adr "$tmp/none.md"

# record-rule mis-attribution: an alert without a link must not borrow the runbook of the record rule after it
cat > "$tmp/rec.rules.yml" <<'Y'
groups:
  - name: g
    rules:
      - alert: Bare
        expr: up == 0
      - record: job:up:sum
        expr: sum(up)
        annotations:
          runbook: "svc/RUNBOOK.md#filled-text"
Y
red alert-record-misattribution "Bare has no runbook annotation" alerts "$tmp/rec.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
printf 'groups:\n  - rules:\n      - {alert: Flow, expr: up == 0, annotations: {runbook: "x/RUNBOOK.md#filled-text"}}\n' > "$tmp/flow.rules.yml"
red alert-flow-style "flow-style rule not understood" alerts "$tmp/flow.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
printf 'groups:\n  - rules:\n      - expr: up == 0\n        alert: Late\n' > "$tmp/late.rules.yml"
red alert-key-not-first "not the first key" alerts "$tmp/late.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
# the annotation forms the modules really use
for form in 'runbook_url: "RUNBOOK.md#Filled-Text"' 'runbook_anchor: "filled-text"'; do
  printf 'groups:\n  - rules:\n      - alert: X\n        annotations:\n          %s\n' "$form" > "$tmp/form.rules.yml"
  green "alert-form-${form%%:*}" alerts "$tmp/form.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
done
printf 'groups:\n  - rules:\n      - alert: X\n        annotations:\n          runbook_anchor: "gone"\n' > "$tmp/form2.rules.yml"
red alert-anchor-form-unresolved "does not resolve" alerts "$tmp/form2.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
# default runbook = <rules dir>/../RUNBOOK.md
mkdir -p "$tmp/mod/alerts"; cp "$tmp/g/RUNBOOK.md" "$tmp/mod/RUNBOOK.md"; cp "$tmp/g/a.rules.yml" "$tmp/mod/alerts/a.rules.yml"
green alert-default-runbook alerts "$tmp/mod/alerts/a.rules.yml"
# fences and comments
mkdir -p "$tmp/fence"; cp "$tmp/g/0001-use-x.md" "$tmp/fence/0001-use-x.md"
# shellcheck disable=SC2016
printf '\n```\nTODO: this is sample text\n{{ example }}\nStatus: bogus\n```\n' >> "$tmp/fence/0001-use-x.md"
green fenced-todo-and-status adr "$tmp/fence/0001-use-x.md"
ph_i=0
for ph in '<FILL ME>' 'todo: later' '- TODO write this' 'TBD'; do
  ph_i=$((ph_i+1)); cp "$tmp/g/pr.md" "$tmp/ph.md"; printf '\n%s\n' "$ph" >> "$tmp/ph.md"
  red "placeholder-form-$ph_i" "placeholder" pr "$tmp/ph.md"
done
mkdir -p "$tmp/cm"; python3 -I -B -c '
import re,sys
t=open(sys.argv[1]).read(); open(sys.argv[2],"w").write(re.sub(r"(## Rollback\n).*?(\n## Operations)", r"\1<!-- only a comment -->\n\2", t, flags=re.S))' "$tmp/g/pr.md" "$tmp/cm/pr.md"
red comment-only-section "'Rollback' is empty" pr "$tmp/cm/pr.md"
mut adr-trailing "$tmp/g/0001-use-x.md" 's/^Status: accepted/Status: accepted (for now)/'
red adr-status-trailing-text "adr-status" adr "$tmp/adr-trailing/0001-use-x.md"
mut adr-self "$tmp/g/0001-use-x.md" 's/^Status: accepted/Status: superseded\
Superseded by: ADR-0001/'
red adr-superseded-by-itself "points at the record itself" adr "$tmp/adr-self/0001-use-x.md"
mut adr-oneopt "$tmp/g/0001-use-x.md" '/^- filled text (reversal R2): rejected because filled text$/d'
red adr-no-options "fewer than two options" adr "$tmp/adr-oneopt/0001-use-x.md"
mut adr-noreason "$tmp/g/0001-use-x.md" 's/: rejected because filled text$/: not great/'
red adr-option-no-reason "without 'rejected because" adr "$tmp/adr-noreason/0001-use-x.md"
mut adr-nolevel "$tmp/g/0001-use-x.md" '/^Reversal level:/d'
red adr-level-missing "adr-level: no 'Reversal level" adr "$tmp/adr-nolevel/0001-use-x.md"
mut adr-badlevel "$tmp/g/0001-use-x.md" 's/^Reversal level: R2/Reversal level: R9/'
red adr-level-out-of-scale "adr-level: no 'Reversal level" adr "$tmp/adr-badlevel/0001-use-x.md"
mut adr-bareLevel "$tmp/g/0001-use-x.md" 's/^Reversal level: R2.*$/Reversal level: R2/'
red adr-level-no-estimate "adr-level: no 'Reversal level" adr "$tmp/adr-bareLevel/0001-use-x.md"
mut adr-optlevel "$tmp/g/0001-use-x.md" 's/ (reversal R2)//'
red adr-option-no-level "adr-level: option without '(reversal" adr "$tmp/adr-optlevel/0001-use-x.md"
mut adr-none "$tmp/g/0001-use-x.md" '/^## Reversal trigger$/,$ s/^filled text$/None/'
red adr-reversal-none "adr-reversal" adr "$tmp/adr-none/0001-use-x.md"

# unclosed fences hide everything after them: a FAIL, not a pass
mkdir -p "$tmp/fo"; { cat "$tmp/g/pr.md"; printf '\n```\n{{unfilled}}\n'; } > "$tmp/fo/pr.md"
red fence-open-pr "fence-open" pr "$tmp/fo/pr.md"
{ cat "$tmp/g/RUNBOOK.md"; printf '\n```\nstray\n'; } > "$tmp/fo/RUNBOOK.md"
red fence-open-runbook "fence-open" runbook "$tmp/fo/RUNBOOK.md"
printf 'groups:\n  - rules:\n      - alert: X\n        annotations:\n          runbook_url: "https://example.invalid/RUNBOOK.md#filled-text"\n' > "$tmp/ext.rules.yml"
red alert-external-link "external link not checkable" alerts "$tmp/ext.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
printf 'groups:\n  - rules:\n      - alert: X\n        annotations:\n          runbook: "x/RUNBOOK.md#filled.text"\n' > "$tmp/punct.rules.yml"
red alert-anchor-punctuation "does not resolve" alerts "$tmp/punct.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
printf 'groups:\n  - rules:\n      - alert: X\n        annotations:\n          runbook: "x/RUNBOOK.md#impact"\n' > "$tmp/h3.rules.yml"
mkdir -p "$tmp/single"; sed '/^## SecondAlert$/,$d' "$tmp/g/RUNBOOK.md" > "$tmp/single/RUNBOOK.md"
red alert-anchor-level-three "does not resolve" alerts "$tmp/h3.rules.yml" --runbook "$tmp/single/RUNBOOK.md"
mkdir -p "$tmp/dup"; { cat "$tmp/g/RUNBOOK.md"; printf '\n## Filled Text\n\n### What fired\nx\n'; } > "$tmp/dup/RUNBOOK.md"
red runbook-duplicate-heading "duplicate level-two heading" alerts "$tmp/g/a.rules.yml" --runbook "$tmp/dup/RUNBOOK.md"
printf 'groups:\n  - rules:\n      - alert: X\n        annotations:\n          description: |\n            runbook: "x/RUNBOOK.md#filled-text"\n' > "$tmp/scalar.rules.yml"
red alert-link-inside-block-scalar "X has no runbook annotation" alerts "$tmp/scalar.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
mut adr-none2 "$tmp/g/0001-use-x.md" '/^## Reversal trigger$/,$ s/^filled text$/None at this time./'
red adr-reversal-none-at-this-time "adr-reversal" adr "$tmp/adr-none2/0001-use-x.md"
mut adr-cond "$tmp/g/0001-use-x.md" '/^## Reversal trigger$/,$ s/^filled text$/None until p99 exceeds 200 ms for a week./'
green adr-reversal-none-with-condition adr "$tmp/adr-cond/0001-use-x.md"
cp "$tmp/g/pr.md" "$tmp/midline.md"; printf '\nSome TODO: fill in\n' >> "$tmp/midline.md"
red placeholder-midline-marker "placeholder" pr "$tmp/midline.md"
cp "$tmp/g/pr.md" "$tmp/bare.md"; printf '\nTODO\n' >> "$tmp/bare.md"
red placeholder-bare-todo "placeholder" pr "$tmp/bare.md"
cp "$tmp/g/pr.md" "$tmp/prose.md"; printf '\nRemoved the TODO comments from the parser.\nGrep for FIXME markers.\n' >> "$tmp/prose.md"
green placeholder-prose-mentions pr "$tmp/prose.md"
mut adr-never "$tmp/g/0001-use-x.md" '/^## Reversal trigger$/,$ s/^filled text$/Never./'
red adr-reversal-never "adr-reversal" adr "$tmp/adr-never/0001-use-x.md"

# neuter mutations: the guarded rule is gone, so its red fixture must now pass (rc 0), the unmutated checker must be red on
# it, and the mutation itself must have applied (cmp) and still compile. The mutation is a literal python replace (the same
# on GNU and BSD hosts). neuter NAME OLD NEW KIND ARGS...   (GONE=text: assert the output no longer says text instead of rc 0; WANT_RC=n: the unmutated rc, default 1)
neuter() { local n="$1" old="$2" new="$3" kind="$4" rc; shift 4
  if ! python3 -I -B -c '
import sys
s = open(sys.argv[1]).read()
if sys.argv[3] not in s:
    sys.exit(3)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))' "$chk" "$tmp/mut-$n.py" "$old" "$new" || cmp -s "$chk" "$tmp/mut-$n.py"; then note bad "neuter $n: mutation did not apply"; return; fi
  if ! python3 -I -B -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' "$tmp/mut-$n.py" 2>/dev/null; then note bad "neuter $n: mutated copy does not compile"; return; fi
  run "$kind" "$@" >/dev/null; rc=$?
  if [ $rc -ne "${WANT_RC:-1}" ]; then note bad "neuter $n: unmutated checker rc=$rc on its fixture, want ${WANT_RC:-1}"; return; fi
  if [ -n "${GONE:-}" ]; then
    mo=$(python3 -I -B "$tmp/mut-$n.py" "$kind" "$@" 2>&1 || true)   # rc is not asserted here (the mutant may still exit non-zero); only whether its output still carries the rule's message
    if grep -q -- "$GONE" <<<"$mo"; then note bad "neuter $n: rule still fires"; else note ok; fi
    return
  fi
  if python3 -I -B "$tmp/mut-$n.py" "$kind" "$@" >/dev/null 2>&1; then note ok; else note bad "neuter $n: red fixture still red (case vacuous)"; fi; }
eval "$(declare -f neuter | sed '1s/^neuter/neuter_core/')"
neuter() { local ok0=$ok; neuter_core "$@"; if [ "$ok" -gt "$ok0" ]; then echo "MUTATION-RED: $1"; fi; }
neuter placeholder 'PLACEHOLDER = re.compile(' 'PLACEHOLDER = re.compile(r"(?!x)x") if True else re.compile(' adr "$tmp/ph-adr/0001-use-x.md"
neuter status 'if st not in STATUS:' 'if False:' adr "$tmp/adr-badstatus/0001-use-x.md"
neuter section-empty 'elif not COMMENT.sub("", got[n]).strip():' 'elif False:' pr "$tmp/pr-empty/pr.md"
neuter section-missing 'if n not in got:' 'if n not in got:
            continue
        elif False:' pr "$tmp/pr-no-notval/pr.md"
neuter alert-link 'a.lower() in anchors' 'True' alerts "$tmp/al-bad-anchor/a.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
neuter adr-name 'if not nm:' 'if False:' adr "$tmp/badname/adr-1.md"
neuter adr-supersede 'if st == "superseded" and not' 'if False and not' adr "$tmp/super-dangling/0001-use-x.md"
neuter runbook-entry 'need_sections("## %s' '(lambda *a: None)("## %s' runbook "$tmp/rb-no-rollback/RUNBOOK.md"
WANT_RC=2 neuter zero-files 'if not files:' 'if False:' alerts --runbook "$tmp/g/RUNBOOK.md"
neuter options 'if len(bullets) < 2:' 'if False:' adr "$tmp/adr-oneopt/0001-use-x.md"
neuter fence-open 'if fence_open(raw):' 'if False:' pr "$tmp/fo/pr.md"
neuter adr-level 'if not lm or len(lm.group(2).split()) < 2:' 'if False:' adr "$tmp/adr-nolevel/0001-use-x.md"
neuter adr-option-level 'if not re.search(r"\breversal R' 'if False and not re.search(r"\breversal R' adr "$tmp/adr-optlevel/0001-use-x.md"
neuter reversal 'if raw_t and (not t or' 'if False and (not t or' adr "$tmp/adr-none/0001-use-x.md"
neuter external-link 'if "://" in val:' 'if False:' alerts "$tmp/ext.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
neuter annotation-scope 'if k and bi == ci:' 'if k:' alerts "$tmp/scalar.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
neuter heading-level 'r"^##\s+(.*?)\s*$"' 'r"^#{2,3}\s+(.*?)\s*$"' alerts "$tmp/h3.rules.yml" --runbook "$tmp/single/RUNBOOK.md"
neuter duplicate-heading 'for d in dups:' 'for d in []:' alerts "$tmp/g/a.rules.yml" --runbook "$tmp/dup/RUNBOOK.md"
GONE=flow-style neuter flow-style 'ln) and re.search' 'ln) and False and re.search' alerts "$tmp/flow.rules.yml" --runbook "$tmp/g/RUNBOOK.md"

if [ $bad -eq 0 ]; then echo "$ok ok"; exit 0; fi
echo "$bad failed ($ok ok)"; exit 1
