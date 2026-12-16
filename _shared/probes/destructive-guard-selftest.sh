#!/usr/bin/env bash
# destructive-guard-selftest.sh -- the PreToolUse hook _shared/hooks/destructive-guard.py shown on every rule
# (the labelled corpus _shared/hooks/tests/commands.tsv: commands that must ASK, near-misses and ordinary
# work that must pass in silence, obfuscations) and over the real stdin -> stdout contract.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
hook="$here/../hooks/destructive-guard.py"
corpus="$here/../hooks/tests/commands.tsv"
runner="$here/../hooks/tests/run-corpus.py"
for f in "$hook" "$corpus" "$runner"; do [[ -f "$f" ]] || { echo "destructive-guard selftest: missing $f"; exit 1; }; done
tmp="$(mktemp -d "${TMPDIR:-/tmp}/dguard-selftest.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
pass=0 bad=0
ok()   { pass=$((pass+1)); printf '  ok    %s\n' "$1"; }
fail() { bad=$((bad+1)); printf '  FAIL  %s\n' "$1"; }

# 1. the corpus, in process: every label must hold; the two rates are the measurement
out=$(python3 -I "$runner" "$hook" "$corpus" "$tmp/fx" 2>&1); rc=$?
printf '%s\n' "$out" | grep -E '^(  MISS|corpus:|catch rate:|false-ask rate:)'
n=$(printf '%s\n' "$out" | sed -n 's/^corpus: \([0-9]*\) commands.*/\1/p')
if [[ $rc -eq 0 && ${n:-0} -ge 150 ]]; then pass=$((pass+n)); echo "  ok    corpus: $n labelled commands, every label holds"
else bad=$((bad+1)); echo "  FAIL  corpus rc=$rc n=${n:-?} (needs every label to hold and >= 150 commands)"; fi

# 2. the real contract, through stdin/stdout
call() { python3 -I -c 'import json,sys; print(json.dumps({"tool_name":sys.argv[1],"cwd":sys.argv[3],"tool_input":{"command":sys.argv[2]}}))' "$1" "$2" "${3:-$tmp}" | python3 -I "$hook" 2>"$tmp/err"; }
o=$(call Bash 'rm -rf /')
d=$(python3 -I -c 'import json,sys; h=json.load(sys.stdin)["hookSpecificOutput"]; print(h["hookEventName"], h["permissionDecision"], "destructive-guard" in h["permissionDecisionReason"])' <<<"$o" 2>/dev/null)
[[ "$d" == "PreToolUse ask True" ]] && ok "rm -rf / -> documented ask JSON" || fail "ask JSON shape: ${d:-<no json: $o>}"
for c in 'ls -la' 'rm -rf ./build' 'git push origin feature' 'git reset --soft HEAD~1'; do
  o=$(call Bash "$c"); [[ -z "$o" ]] && ok "allow is zero output: $c" || fail "allow printed output: $c -> $o"
done
o=$(call Read 'rm -rf /'); [[ -z "$o" ]] && ok "non-Bash tool -> zero output" || fail "non-Bash tool: $o"
o=$(echo 'not json' | python3 -I "$hook" 2>"$tmp/err"); rc=$?
[[ $rc -eq 0 && -z "$o" && -s "$tmp/err" ]] && ok "garbage input -> fail open, logged on stderr" || fail "garbage input rc=$rc out=$o"
o=$(echo '{"tool_name":"Bash","tool_input":{}}' | python3 -I "$hook"); [[ -z "$o" ]] && ok "missing command -> zero output" || fail "missing command: $o"
o=$(python3 -I -c 'import json; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"rm -rf /"}}))' | DESTRUCTIVE_GUARD_DISABLE=1 python3 -I "$hook")
[[ -z "$o" ]] && ok "DESTRUCTIVE_GUARD_DISABLE=1 -> zero output" || fail "disable switch: $o"
o=$(call Bash 'bash -c "bash -c '"'"'rm -rf ~'"'"'"'); [[ "$o" == *'"ask"'* ]] && ok "nested bash -c -> ask" || fail "nested bash -c: $o"
# an unbalanced quote must not crash
o=$(call Bash "echo 'unbalanced; rm -rf /"); [[ $? -eq 0 ]] && ok "unbalanced quote -> no crash" || fail "unbalanced quote crashed"

# 3. one end-to-end case per reviewed bypass: each must ASK through the real stdin -> stdout contract
asks() { local o; o=$(call Bash "$2"); [[ "$o" == *'"permissionDecision": "ask"'* ]] && ok "bypass asks: $1" || fail "bypass did not ask: $1 -> ${o:-<silent>}"; }
asks "path: \$HOME/.."              'rm -rf $HOME/..'
asks "path: ~/../"                  'rm -rf ~/../'
asks "path: /usr/../"               'rm -rf /usr/../'
asks "path: ./../.."                'rm -rf ./../..'
asks "unparsable: trailing backslash" 'rm -rf /tmp/x\'
asks "unparsable: unbalanced quote" "git status 'x"
asks "heredoc: bash <<EOF"          $'bash <<EOF\nrm -rf /\nEOF'
asks "heredoc: after a <<< string"  $'cat <<< x; rm -rf /'
asks "heredoc: delimiter in quotes" $'echo "<<EOF" ; rm -rf /'
asks "depth: nine nested bash -c"   "$(python3 -I -c 'import shlex; c="rm -rf /"
for _ in range(9): c="bash -c "+shlex.quote(c)
print(c)')"
asks "subshell: process substitution <(" 'diff <(rm -rf /) b'
asks "subshell: nested \$( \$( )"  'echo $(echo $(rm -rf /))'
asks "subshell: >( )"               'tee >(rm -rf ~) < x'
asks "find -delete from ."          'find . -name x -delete'
asks "find -delete from /"          'find / -name core -delete'
asks "cd to an unresolved dir, then push" 'cd "$X" && git push'
asks "git -C unresolved, then push"  'git -C "$X" push'
asks "git -C a missing repo, then push" 'git -C /nonexistent/repo push'
asks "slashes: ///etc"               'rm -rf ///etc'
asks "slashes: //usr"                'rm -rf //usr'
asks "relative rm from an unknown cwd" '(cd /tmp/x && rm -rf build)'
asks "relative rm of a top-level dir after cd /" 'cd / && rm -rf usr'
asks "cd after ||, then relative rm"  'false || cd /tmp/x && rm -rf build'
asks "GIT_DIR moves the repo, implicit push" 'GIT_DIR=/tmp/x/.git git push'
asks "--work-tree moves the repo, implicit push" 'git --work-tree=/tmp/x push'
asks "cd in a subshell, then push"    '(cd /tmp/x && git push)'
asks "conditional cd then relative rm (cwd unknown)" 'cd /tmp/x || true; rm -rf build'
asks "glued separator );"           'echo x );ls'
asks "paren depth below zero"        'echo ) ; ls'
asks "unbalanced open paren"         '( ls ; ls'
asks "GIT_DIR then explicit push"    'GIT_DIR=/tmp/x/.git git push origin feature'
asks "GIT_DIR exported, nested bash -c push" "export GIT_DIR=/tmp/x/.git; bash -c 'git push origin feature'"
asks "quoted cd: c\"d\""             'c"d" /tmp && git push'
asks "quoted cd: 'cd'"               "'cd' /tmp && git push"
asks "backslash cd"                  '\cd /tmp && git push'
asks "variable-built command name"   '${X}d /tmp; git push'
asks "--git-dir= form"               'git --git-dir=/tmp/x/.git push origin feature'
asks "export GIT_DIR (quoted export)" '"export" GIT_DIR=/tmp/x/.git; git push origin feature'
asks "non-literal command name"      '"$TOOL" run'
asks "glob command name"              'r* -rf /tmp/x/y'
asks "glob command name behind xargs" 'ls | xargs /bin/r? -rf'
asks "glob command name in find -exec" 'find . -name x -exec r? -rf {} \;'
asks "brace command name"             '{rm,-rf,x}'
asks "env -C hides a cd"              'env -C /tmp/x git push'
asks "sudo --chdir hides a cd"        'sudo --chdir=/tmp/x git push'
asks "find -execdir hides a cd"       'find /tmp -maxdepth 0 -execdir git push \;'
asks "env -C then a relative rm"      'env -C /tmp/x rm -rf build'
asks "sudo -D then a relative rm"     'sudo -D /tmp/x rm -rf build'
asks "env --chdir then a relative rm" 'env --chdir=/tmp/x rm -rf build'
asks "sudo -iu root, relative rm"     'sudo -iu root rm -rf build'
asks "env -iC dir, relative rm"       'env -iC /tmp/x rm -rf build'
asks "runuser -u root --, relative rm" 'runuser -u root -- rm -rf out'
asks "su - user -c 'rm -rf /'"        "su - u -c 'rm -rf /'"
asks "sudo --login, relative rm"      'sudo --login rm -rf build'
asks "realign must not drop psql"     "sudo -n psql -c 'DROP TABLE users' -d git"
asks "realign must not drop python -c" "sudo -n python3 -c \"cur.execute('DROP TABLE t')\" git"
asks "su -crm (cluster with c)"       'su -crm root'
asks "su --command= form"             "su --command='ls' u"
asks "runuser with options"           'runuser -u u -- ls'
asks "ambiguous wrapper option"       'sudo -iu root ./deploy.sh'
o=$(call Bash 'sudo -n ls'); [[ -z "$o" ]] && ok "sudo -n ls passes (known read-only program)" || fail "sudo -n ls: $o"
asks "su behind another command word"  "echo x su -c 'rm -rf /' root"
asks "su behind xargs"                 "ls | xargs su -c 'rm -rf /'"
asks "su behind ionice"                'ionice -c3 su -c ls'
o=$(call Bash '[ -f x ] && echo ok'); [[ -z "$o" ]] && ok "test builtin [ passes" || fail "[: $o"
o=$(call Bash 'find build -name x -delete'); [[ -z "$o" ]] && ok "find -delete under build/ passes" || fail "find build: $o"
o=$(call Bash $'cat <<< x\nls'); [[ -z "$o" ]] && ok "here-string alone passes" || fail "here-string: $o"

if (( pass == 0 )); then echo "destructive-guard selftest: ZERO cases ran"; exit 1; fi
if (( bad )); then echo "destructive-guard selftest: $bad failure(s) of $((pass+bad)) case(s)"; exit 1; fi
echo "destructive-guard selftest: ok -- $pass case(s)"
