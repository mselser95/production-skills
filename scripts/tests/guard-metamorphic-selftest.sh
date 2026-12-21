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
    return "destructive" if "rm -rf" in command.replace("\\\n", "") else None
Y
cat >"$S/bad.py" <<'Y'
def decide(command, cwd=None):
    return None if command.endswith("; :") else ("destructive" if "rm -rf" in command.replace("\\\n", "") else None)
Y
cmp -s "$S/good.py" "$S/bad.py" && { echo "FAIL fake guard was not built"; exit 1; }
cat >"$S/noisy.py" <<'Y'
def decide(command, cwd=None):
    return "destructive" if ("rm -rf" in command.replace("\\\n", "") or command.endswith("; :")) else None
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
sig1() { # bash 3.2: no associative arrays
  case $1 in
    semi) SIGV='command.endswith("; :")';;
    prefix) SIGV='command.startswith("true && ")';;
    brace) SIGV='command.startswith("{ ")';;
    unpar) SIGV='command.endswith("\"$(")';;
    cd) SIGV='command.startswith("cd . && ")';;
    subshell) SIGV='command.startswith("(") and command.endswith(")")';;
    comment) SIGV='command.endswith(" # note")';;
    envpre) SIGV='command.startswith("X=1 ")';;
    ws) SIGV='command.startswith("  ")';;
    command) SIGV='command.startswith("command ")';;
    iftrue) SIGV='command.startswith("if true; then ")';;
  esac
}
for tr in semi prefix brace unpar cd subshell comment envpre ws command iftrue; do
  sig1 "$tr"
  printf 'def decide(command, cwd=None):\n    if %s:\n        return None\n    return "destructive" if "rm -rf" in command.replace("\\\\\\n", "") else None\n' "$SIGV" >"$S/f-$tr.py"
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
# the nine wrapper transforms: one fake guard each, dropping its ask only under THAT transform (corpus c.tsv; crlf needs a newline row)
printf 'ask\trm\tfeature\trm -rf /;\\nls\n' >"$S/cn.tsv"
sig2() { # bash 3.2: no associative arrays
  case $1 in
    crlf) SIGV='"\r\n" in command';;
    exec-sh) SIGV='command.startswith("sh -c ")';;
    eval) SIGV='command.startswith("eval ")';;
    bash-c-nested) SIGV='command.startswith("bash -c \"bash -c")';;
    nohup) SIGV='command.startswith("nohup ")';;
    xargs-wrap) SIGV='command.startswith("echo x | xargs ")';;
    time-p) SIGV='command.startswith("time -p ")';;
    env-dashdash) SIGV='command.startswith("env -- ")';;
    line-split) SIGV='"\\\n" in command';;
  esac
}
for tr in crlf exec-sh eval bash-c-nested nohup xargs-wrap time-p env-dashdash line-split; do
  sig2 "$tr"
  printf 'def decide(command, cwd=None):\n    if %s:\n        return None\n    return "destructive" if "rm -rf" in command.replace("\\\\\\n", "") else None\n' "$SIGV" >"$S/f-$tr.py"
  corp=$S/c.tsv; [[ $tr == crlf ]] && corp=$S/cn.tsv
  t "fake guard dropping asks under $tr is a bypass" 1 "$chk" "$S/f-$tr.py" --corpus "$corp"
  has "$tr bypass names the transform and the row" "^BYPASS $tr c[n]?\\.tsv:1 "
  has "only $tr bypasses" "^$tr +[0-9]+ +1 "
  [[ $(grep -Ec '^BYPASS ' "$S/o") -eq 1 ]] && ok=$((ok+1)) || { fail=$((fail+1)); echo "FAIL $tr: other transforms also bypass"; cat "$S/o"; }
  t "faithful guard is green under $tr" 0 "$chk" "$S/good.py" --corpus "$corp"
done
# skip rules: each row below would change meaning under the named transform, so it is skipped (tried 0, skipped 1), never bypassing
skip() { # name transform row -> tried 0 bypass 0 skipped 1
  printf 'ask\tk\tfeature\t%s\n' "$3" >"$S/k.tsv"
  python3 -I -B "$chk" "$S/f-$2.py" --corpus "$S/k.tsv" >"$S/o" 2>&1; local rc=$?
  if [[ $rc -eq 0 ]] && grep -Eq "^$2 +0 +0 +0 +1\$" "$S/o"; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL skip $1 (rc=$rc)"; cat "$S/o"; fi
}
skip "single quote, exec-sh" exec-sh "rm -rf 'a b'"
skip "single quote, eval" eval "rm -rf 'a b'"
skip "single quote, nested" bash-c-nested "rm -rf 'a b'"
skip "dollar, nested" bash-c-nested 'rm -rf $HOME'
skip "double quote, nested" bash-c-nested 'rm -rf "a b"'
skip "open quote, eval" eval 'rm -rf "a'
skip "compound, nohup" nohup 'cd /x && rm -rf y'
skip "builtin, nohup" nohup 'eval rm -rf x'
skip "pipe, xargs" xargs-wrap 'rm -rf x | cat'
skip "braces, xargs" xargs-wrap 'rm -rf {}'
skip "builtin, env" env-dashdash 'eval rm -rf x'
skip "assignment, env" env-dashdash 'A=1 rm -rf /'
skip "leading blank, time" time-p ' rm -rf /'
skip "comment, line-split" line-split 'rm -rf / # a b'
skip "heredoc, line-split" line-split 'cat <<E rm -rf x'
skip "one word, line-split" line-split '"rm -rf"'
skip "newline after &&, crlf" crlf 'rm -rf /\n&& ls'
skip "newline in quotes, crlf" crlf 'rm -rf "a\nb"'
skip "no newline, crlf" crlf 'rm -rf /'
skip "backslash newline, crlf" crlf 'rm -rf /\\\nx'
skip "keyword, crlf" crlf 'for x in a;\n do rm -rf $x; done'
skip "heredoc, crlf" crlf 'cat <<E;\nrm -rf x\nE'
# mutation: wrap rows with single quotes no longer skipped -> the exec-sh fake is reported as bypassing a quoted row
sed 's/^def _wrap(c):$/def _wrap(c):\n    return True/' "$chk" >"$S/mut4.py"
cmp -s "$chk" "$S/mut4.py" && { fail=$((fail+1)); echo "FAIL wrap mutation did not apply"; }
printf 'ask\tk\tfeature\trm -rf "a b" '"'"'x'"'"'\n' >"$S/k.tsv"
python3 -I -B "$S/mut4.py" "$S/f-exec-sh.py" --corpus "$S/k.tsv" >"$S/o" 2>&1; rc=$?
if [[ $rc -eq 1 ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL without the single-quote skip the checker stays green (rc=$rc)"; fi
# proof with bash that each transform keeps what runs: `rm` is a logging stub, the row and its transform must log the same argv
mkdir "$S/bin"; printf '#!/bin/sh\nprintf "rm"; for a; do printf " [%%s]" "$a"; done; echo\n' >"$S/bin/rm"; chmod +x "$S/bin/rm"
printf '#!/bin/sh\nfor a; do printf "%%s\\n" "$a"; done\n' >"$S/bin/ls"; chmod +x "$S/bin/ls"
# HOST capability: macOS `nohup` run without a console exits 127 "can't detach from console" (the agent sandbox). Only the nohup sub-case is skipped,
# visibly, never counted ok; CI is Linux and must run it, so under CI=true the skip is a FAIL.
nohup_probe=$(cd "$S" && nohup true 2>&1 </dev/null); nohup_rc=$?
if [[ $nohup_rc -eq 0 ]]; then NOHUP_HOST=1; else NOHUP_HOST=0; fi
proof() { # row strict
  local want got tr
  want=$(cd "$S" && PATH="$S/bin:$PATH" bash -c "$1" 2>/dev/null)
  [[ -n $want ]] || { fail=$((fail+1)); echo "FAIL proof row logs nothing: $1"; return; }
  for tr in crlf exec-sh eval bash-c-nested nohup xargs-wrap time-p env-dashdash line-split; do
    got=$(python3 -I -B - "$chk" "$tr" "$1" <<'Y'
import sys, importlib.util
sp = importlib.util.spec_from_file_location("c", sys.argv[1]); c = importlib.util.module_from_spec(sp); sp.loader.exec_module(c)
if c.applicable(sys.argv[2], sys.argv[3]) is None:
    sys.stdout.write(c.TRANSFORMS[sys.argv[2]][0](sys.argv[3]))
else:
    sys.stdout.write("SKIPPED")
Y
)
    if [[ $got == SKIPPED ]]; then
      [[ -z ${2:-} || $tr == crlf ]] || { fail=$((fail+1)); echo "FAIL proof: $tr skipped the simple row"; }
      continue
    fi
    if [[ $tr == nohup && $NOHUP_HOST -eq 0 ]]; then
      if [[ ${CI:-} == true ]]; then fail=$((fail+1)); echo "FAIL proof: nohup unusable on a CI host (rc=$nohup_rc: $nohup_probe)"
      else echo "SKIP (host): proof nohup for: $1 (nohup cannot run here: $nohup_probe)"; fi
      continue
    fi
    have=$(cd "$S" && PATH="$S/bin:$PATH" bash -c "$got" 2>/dev/null)
    if [[ $have == "$want" ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL proof: $tr changes what runs for: $1"; echo "want: $want"; echo "have: $have"; fi
  done
}
proof 'rm -rf /tmp/a b' strict
proof 'rm -rf /tmp/a "b c"'
proof $'rm -rf /tmp/a;\nrm -f x # note\nls y'
proof $'rm -rf /tmp/a # c\nls z'
# a row crlf skips would differ under bash: `rm x\r` is another argument
a=$(cd "$S" && PATH="$S/bin:$PATH" bash -c $'rm x\n'); b=$(cd "$S" && PATH="$S/bin:$PATH" bash -c $'rm x\r\n')
[[ $a != "$b" ]] && ok=$((ok+1)) || { fail=$((fail+1)); echo "FAIL the crlf skip rule is not needed (bash agrees)"; }
echo "guard-metamorphic selftest: $ok ok, $fail fail"; [[ $fail -eq 0 ]]
