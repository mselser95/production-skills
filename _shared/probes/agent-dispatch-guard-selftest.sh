#!/usr/bin/env bash
# agent-dispatch-guard-selftest.sh — every decision of the Agent-tool hook shown
# on an input where it must fire, and on one where it must not.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
hook="$here/../hooks/agent-dispatch-guard.sh"
[[ -f "$hook" ]] || { echo "agent-dispatch-guard selftest: hook not found at $hook"; exit 1; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-selftest.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/governed/.prod/context" "$tmp/governed-ctx/.prod/context" "$tmp/plain"
touch "$tmp/governed/production.yaml" "$tmp/governed-ctx/production.yaml" "$tmp/governed-ctx/.prod/context/resolved-context-x.yaml"
pass=0 bad=0

run() { # name kind prompt cwd want(allow|deny) needle
  local name="$1" kind="$2" prompt="$3" cwd="$4" want="$5" needle="${6:-}"
  local out dec
  out=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Agent","cwd":sys.argv[3],"tool_input":{"subagent_type":sys.argv[1],"prompt":sys.argv[2]}}))' "$kind" "$prompt" "$cwd" | bash "$hook" 2>/dev/null)
  dec=$(python3 -c 'import json,sys; d=json.load(sys.stdin)["hookSpecificOutput"]; print(d["permissionDecision"], "injected" if "updatedInput" in d else "plain", d.get("permissionDecisionReason",""))' <<<"$out" 2>/dev/null)
  if [[ "$dec" == "$want"* && "$dec" == *"$needle"* ]]; then pass=$((pass+1)); printf '  ok    %s\n' "$name"
  else bad=$((bad+1)); printf '  FAIL  %s -> %s\n' "$name" "${dec:-<no json: $out>}"; fi
}

run "fork + implement -> deny"                 fork            "Implement the T3 task and commit"           "$tmp/plain"        deny  "never runs in a fork"
run "fork + research only -> allow+budget"      fork            "Research only, no files written: map envs"  "$tmp/plain"        allow injected
run "gp + implement, governed, no ctx -> deny"  general-purpose "Implement the endpoint and add a test"      "$tmp/governed"     deny  "prod-spec"
run "gp + implement, governed, ctx -> deny"     general-purpose "Implement the endpoint and add a test"      "$tmp/governed-ctx" deny  "prod-implementer"
run "gp + implement, ungoverned -> allow+budget" general-purpose "Implement the endpoint and add a test"     "$tmp/plain"        allow injected
run "gp + read-only validator, governed -> deny" general-purpose "READ-ONLY validator: review commit; never edit permanently" "$tmp/governed" deny "prod-validator"
run "gp + read-only validator, plain -> allow"  general-purpose "READ-ONLY validator: review commit; never edit permanently" "$tmp/plain" allow injected
run "gp + recon, governed -> deny (scout)"       general-purpose "Inventory every adapter and list all ports" "$tmp/governed"     deny  "prod-scout"
run "gp + anything else, governed -> deny"       general-purpose "Summarise the README"                      "$tmp/governed"     deny  "pinned agent"
run "fork + research, governed -> deny"          fork            "Research only, no files written: map envs"  "$tmp/governed"     deny  "pinned agent"
run "Explore, governed -> allow+budget"          Explore         "Find where tokens are counted"              "$tmp/governed"     allow injected
run "prod-validator -> allow, untouched"         prod-validator  "Validate commit abc"                        "$tmp/governed"     allow plain
run "prod-implementer -> allow, untouched"      prod-implementer "Implement task T1 and commit"             "$tmp/governed"     allow plain
run "prod-scout -> allow, untouched"            prod-scout      "Inventory the repo"                         "$tmp/governed"     allow plain
run "already injected -> not doubled"           Explore         "Find X [context budget — injected]"         "$tmp/plain"        allow plain
run "spanish implement verb, governed -> deny"  general-purpose "implementá el endpoint y agregá el test"    "$tmp/governed"     deny  "prod-spec"

# non-Agent tool passes through untouched
out=$(echo '{"tool_name":"Bash","tool_input":{"command":"ls"}}' | bash "$hook")
[[ "$out" == *'"allow"'* ]] && { pass=$((pass+1)); echo "  ok    non-Agent tool -> allow"; } || { bad=$((bad+1)); echo "  FAIL  non-Agent tool: $out"; }
# garbage input fails OPEN with a stderr line, exit 0
out=$(echo 'not json' | bash "$hook" 2>"$tmp/err"); rc=$?
[[ $rc -eq 0 && "$out" == *'"allow"'* && -s "$tmp/err" ]] && { pass=$((pass+1)); echo "  ok    garbage input -> fail open, logged"; } || { bad=$((bad+1)); echo "  FAIL  garbage input rc=$rc out=$out"; }
# bypass env
out=$(echo '{"tool_name":"Agent","cwd":"'"$tmp/governed"'","tool_input":{"subagent_type":"fork","prompt":"implement it"}}' | AGENT_GUARD_DISABLE=1 bash "$hook")
[[ "$out" == *'"allow"'* && "$out" == *bypassed* ]] && { pass=$((pass+1)); echo "  ok    AGENT_GUARD_DISABLE=1 -> allow, says so"; } || { bad=$((bad+1)); echo "  FAIL  bypass: $out"; }

# MUTATION CASES: one planted change per copy of the hook; the key fixture of the rule it guards must go RED on the mutant.
# A mutation whose anchor is not found exactly once, or that leaves the copy identical, FAILS loudly.
mutant() { # name old new -> sets MUT to the mutated copy's path; nonzero (and a FAIL) when the anchor misses
  local out="$tmp/mut-$1.sh"
  if ! OLD="$2" NEW="$3" SRC="$hook" OUT="$out" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$hook" "$out"; then
    bad=$((bad+1)); printf '  FAIL  mutation %s: anchor not found exactly once\n' "$1"; return 1
  fi
  MUT="$out"
}
decide() { # mutant kind prompt cwd -> "<permissionDecision> injected|plain" of that hook copy
  python3 -c 'import json,sys; print(json.dumps({"tool_name":"Agent","cwd":sys.argv[3],"tool_input":{"subagent_type":sys.argv[1],"prompt":sys.argv[2]}}))' "$2" "$3" "$4" \
    | bash "$1" 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin)["hookSpecificOutput"]; print(d["permissionDecision"], "injected" if "updatedInput" in d else "plain")' 2>/dev/null
}
red_if() { # name got want : RED only when the mutant decides EXACTLY the planted-change decision (never empty: a crashed mutant prints nothing)
  if [[ -n "$2" && "$2" == "$3" ]]; then pass=$((pass+1)); echo "MUTATION-RED: $1"; else bad=$((bad+1)); printf '  FAIL  mutation %s not RED (mutant decided [%s], wanted [%s])\n' "$1" "$2" "$3"; fi
}
# 1. the read-only declaration ignored -> a fork prompt that names an edit verb but declares itself READ-ONLY (an allow) would be denied
mutant readonly-ignored ' and not READONLY.search(prompt)' '' && red_if readonly-ignored "$(decide "$MUT" fork "READ-ONLY review: edit nothing, never edit permanently" "$tmp/plain")" "deny plain"
# 2. the prod-* pass-through removed -> a pinned agent would be treated like any other and get the budget text injected (its "allow, untouched" would break)
mutant pinned-passthrough-removed 'if kind.startswith("prod-"):' 'if False:' && red_if pinned-passthrough-removed "$(decide "$MUT" prod-implementer "Implement task T1 and commit" "$tmp/governed")" "allow injected"
# 3. the governed-repo gate never fires -> a general-purpose implement in a governed repo (a deny) would be allowed
mutant governed-gate-off '    root = governed(cwd)
    if root:' '    root = None
    if root:' && red_if governed-gate-off "$(decide "$MUT" general-purpose "Summarise the README" "$tmp/governed")" "allow injected"

if (( pass == 0 )); then echo "agent-dispatch-guard selftest: ZERO cases ran"; exit 1; fi
if (( bad )); then echo "agent-dispatch-guard selftest: $bad of $((pass+bad)) case(s) failed"; exit 1; fi
echo "agent-dispatch-guard selftest: ok -- $pass case(s)"
