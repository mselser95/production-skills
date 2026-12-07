#!/usr/bin/env bash
# doc-templates-selftest.sh -- scripts/doc-template-check.py against the real blank templates (must be red), the same
# templates filled in (must be green), and one RED fixture per rule; then four neuter mutations of the checker, each of
# which must let its red fixture through (proof the case is not vacuous).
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
  if [ $rc -eq 1 ] && printf '%s' "$o" | grep -qF -- "$w"; then note ok; else note bad "$n (rc=$rc want '$w')"; fi; }
green() { local n="$1" o rc; shift; o="$(run "$@")"; rc=$?
  if [ $rc -eq 0 ] && printf '%s' "$o" | grep -q 'file(s) ok$'; then note ok; else note bad "$n (rc=$rc)"; fi; }
# fill SRC DST: every {{...}} (multi-line too) becomes "filled text"; the ADR status line gets a real value
fill() { python3 -I -B -c '
import re,sys
t=open(sys.argv[1]).read()
t=re.sub(r"(?m)^Status: \{\{.*?\}\}", "Status: accepted", t, flags=re.S)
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
red adr-supersede-dangling "adr-supersede" adr "$tmp/adr-super/0001-use-x.md"
printf 'Superseded by: ADR-0002\n' >> "$tmp/adr-super/0001-use-x.md"
green adr-supersede-linked adr "$tmp/adr-super/0001-use-x.md"
mkdir -p "$tmp/badname"; cp "$tmp/g/0001-use-x.md" "$tmp/badname/adr-1.md"
red adr-name "adr-name" adr "$tmp/badname/adr-1.md"
mut rb-no-rollback "$tmp/g/RUNBOOK.md" '0,/^### Rollback$/s//### Undo/'
red runbook-entry "missing 'Rollback'" runbook "$tmp/rb-no-rollback/RUNBOOK.md"
mkdir -p "$tmp/rb-none"; printf '# Runbook\n' > "$tmp/rb-none/RUNBOOK.md"
red runbook-no-entry "no level-two alert entry" runbook "$tmp/rb-none/RUNBOOK.md"
mut al-no-link "$tmp/g/a.rules.yml" '/svc\/RUNBOOK.md#secondalert/d'
sed -i.bak '/^          runbook: *$/d;' "$tmp/al-no-link/a.rules.yml"; rm -f "$tmp/al-no-link/"*.bak
red alert-no-annotation "SecondAlert has no runbook annotation" alerts "$tmp/al-no-link/a.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
mut al-bad-anchor "$tmp/g/a.rules.yml" 's/#secondalert/#renamed/'
red alert-bad-anchor "does not resolve" alerts "$tmp/al-bad-anchor/a.rules.yml" --runbook "$tmp/g/RUNBOOK.md"
red usage-error "usage" bogus
red missing-file "unreadable" adr "$tmp/none.md"

# neuter mutations: the guarded rule is gone, so its red fixture must now pass (rc 0)
neuter() { local n="$1" expr="$2" kind="$3"; shift 3; cp "$chk" "$tmp/mut-$n.py"; sed -i.bak "$expr" "$tmp/mut-$n.py"; rm -f "$tmp/mut-$n.py.bak"
  if cmp -s "$chk" "$tmp/mut-$n.py"; then note bad "neuter $n: not applied"; return; fi
  if python3 -I -B "$tmp/mut-$n.py" "$kind" "$@" >/dev/null 2>&1; then note ok; else note bad "neuter $n: red fixture still red (case vacuous)"; fi; }
neuter placeholder 's/^PLACEHOLDER = .*/PLACEHOLDER = re.compile(r"(?!x)x")/' adr "$tmp/ph-adr/0001-use-x.md" 
# ph-adr also carries a TODO line and an unfilled token, both covered by the one regex
neuter status 's/if st not in STATUS:/if False:/' adr "$tmp/adr-badstatus/0001-use-x.md"
neuter section 's/elif not got\[n\].strip():/elif False:/' pr "$tmp/pr-empty/pr.md"
neuter alert-link 's/or a not in anchors/or False/' alerts "$tmp/al-bad-anchor/a.rules.yml" --runbook "$tmp/g/RUNBOOK.md"

if [ $bad -eq 0 ]; then echo "$ok ok"; exit 0; fi
echo "$bad failed ($ok ok)"; exit 1
