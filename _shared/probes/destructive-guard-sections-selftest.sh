#!/usr/bin/env bash
# destructive-guard-sections-selftest.sh -- the second half of the destructive-guard selftest (split from
# destructive-guard-selftest.sh to stay under the per-suite selftest budget): the later review sections, from p408r
# on. Same hook, same helpers; the two files together hold the former single file's cases.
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

call() { python3 -I -c 'import json,sys; print(json.dumps({"tool_name":sys.argv[1],"cwd":sys.argv[3],"tool_input":{"command":sys.argv[2]}}))' "$1" "$2" "${3:-$tmp}" | python3 -I "$hook" 2>"$tmp/err"; }
asks() { local o; o=$(call Bash "$2"); [[ "$o" == *'"permissionDecision": "ask"'* ]] && ok "bypass asks: $1" || fail "bypass did not ask: $1 -> ${o:-<silent>}"; }
allows_silent() { local o; o=$(call Bash "$2"); [[ -z "$o" ]] && ok "comment reading allows: $1" || fail "comment reading asked: $1 -> $o"; }
first() { python3 -I -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"]["permissionDecisionReason"].split("\n")[0])' <<<"$1" 2>/dev/null; }
msg()   { python3 -I -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"]["permissionDecisionReason"])' <<<"$1" 2>/dev/null; }
line1() { local o l; o=$(call Bash "$2"); l=$(first "$o"); [[ "$l" == *"$3"* && "$l" == *"$4"* ]] && ok "line 1 [$1]: $l" || fail "line 1 [$1]: ${l:-<silent>} (wanted '$3' and '$4')"; }

# (shell_payloads: valued -o / -O / --rcfile / --init-file, bundles read letter by letter) and one the walker does not know asks. (2) `r="rm -rf"; $r ~/proj`: a variable that is a whole word and holds several words is split before the command is judged.
# (3) wrappers that run a command: strace / ltrace, firejail, fakeroot, setpriv, gosu, su-exec, arch, and `sg GROUP -c CMD`; an option outside a table asks, a read-only inner command stays allowed.
fail33=$(python3 -I - "$hook" "$tmp" <<'PY' 2>&1
import importlib.util, os, sys
hook, tmp = sys.argv[1:3]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg33_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg33_m%d" % k[0])
# (mutation, rows that must turn SILENT, rows that must turn ASK)
muts = [
    ([('pending.append(sh == "fish" and ch == "C")', 'pass')], ["bash -o pipefail -c 'rm -rf ~/proj'", "bash -eo pipefail -c 'rm -rf ~/proj'", "bash -O extglob -c 'rm -rf ~/proj'"], []),
    ([('                pays.append(argv[i + 1])\n            break', '                pass\n            break')], ["bash -c -- 'rm -rf ~/proj'", "sh -c -- 'rm -rf ~/proj'"], []),
    ([('                    else:\n                        return pays, bad(a)\n            i += 1', '                    else:\n                        pass\n            i += 1')], ["bash -z -c ls"], []),
    ([('                else:\n                    return pays, bad(a)\n            else:', '                else:\n                    pass\n            else:')], ["bash --zzz -c 'ls'"], []),
    ([('if v is not None and v.split() != [v]:', 'if False:')], ['r="rm -rf"; $r ~/proj', 'r="rm -rf"; $r /var/lib/x'], []),
    ([('elif b in ("strace", "ltrace", "firejail"', 'elif b in ("zzz", "ltrace", "firejail"')], ["strace -o x rm -rf /var/lib/x", "strace -f -e trace=open rm -rf /var/lib/x"], []),
    ([('elif b in ("strace", "ltrace", "firejail", "fakeroot", "setpriv", "gosu", "su-exec", "arch")', 'elif b in ("strace", "ltrace", "zzz", "zzz", "zzz", "zzz", "zzz", "zzz")')], ["firejail rm -rf /var/lib/x", "fakeroot rm -rf /var/lib/x", "setpriv --reuid 0 rm -rf /var/lib/x", "gosu user rm -rf /var/lib/x", "su-exec user rm -rf /var/lib/x", "arch -arm64 rm -rf /var/lib/x"], []),
    ([('elif base(t) in ("sg", "newgrp") and k + 1 < len(argv):', 'elif False:')], ["sg root -c 'rm -rf ~/proj'", "sg root rm -rf /var/lib/x"], []),
    ([('    if w in sp.get("sw", ()):', '    if False:')], [], ["arch -arm64 ls", "arch -arm64 make test"]),
    ([('        if sp.get("lany"):', '        if False:')], [], ["firejail --private --net=none ls"]),
    ([('            if b in ("gosu", "su-exec") and not inexact:\n                i += 1', '            if b in ("gosu", "su-exec") and not inexact:\n                i += 0')], ["gosu user rm -rf /var/lib/x"], []),
]
for pairs, silent, asked in muts:
    m = mutant(*pairs)
    n = sum(1 for c in silent if m.decide(c, P) is None) + sum(1 for c in asked if m.decide(c, P) is not None)
    print("%s mutation %s turns %d row(s)" % ("OK" if n else "BAD", pairs[0][0][:40], n))
asks = r"""
bash -o pipefail -c 'rm -rf ~/proj'
bash -eo pipefail -c 'rm -rf ~/proj'
bash -e -o pipefail -c 'rm -rf ~/proj'
sh -o errexit -c 'rm -rf ~/proj'
zsh -o err_exit -c 'rm -rf ~/proj'
bash -O extglob -c 'rm -rf ~/proj'
bash +o history -c 'rm -rf ~/proj'
bash --rcfile x -c 'rm -rf ~/proj'
bash --init-file x -c 'rm -rf ~/proj'
env bash -o pipefail -c 'rm -rf ~/proj'
xargs bash -o pipefail -c 'rm -rf ~/proj'
bash -c -- 'rm -rf ~/proj'
sh -c -- 'rm -rf ~/proj'
bash -euo pipefail -c 'rm -rf ~/proj'
bash --norc -o pipefail -c 'rm -rf ~/proj'
bash --zzz -c 'ls'
r="rm -rf"; $r ~/proj
c=rm; $c -rf ~/proj
r="rm -rf"; $r /var/lib/x
$r ~/proj
r=$(foo); $r x
r="ls -la"; $r ~/proj; rm -rf ~/proj
strace -o x rm -rf /var/lib/x
strace -f -e trace=open rm -rf /var/lib/x
ltrace -o x rm -rf /var/lib/x
sg root -c 'rm -rf ~/proj'
firejail rm -rf /var/lib/x
fakeroot rm -rf /var/lib/x
setpriv --reuid 0 rm -rf /var/lib/x
gosu user rm -rf /var/lib/x
su-exec user rm -rf /var/lib/x
arch -arm64 rm -rf /var/lib/x
caffeinate rm -rf /var/lib/x
time rm -rf /var/lib/x
stdbuf -oL rm -rf /var/lib/x
ionice -c3 rm -rf /var/lib/x
taskset 0x1 rm -rf /var/lib/x
taskset -c 0 rm -rf /var/lib/x
chrt -f 10 rm -rf /var/lib/x
doas rm -rf /var/lib/x
doas -u root rm -rf /var/lib/x
strace --weird rm -rf /var/lib/x
bash -c -e 'rm -rf ~/proj'
bash -ec -- 'rm -rf ~/proj'
bash -o pipefail -o errexit -c 'rm -rf ~/proj'
sudo -u x bash -o pipefail -c 'rm -rf ~/proj'
docker exec c bash -o pipefail -c 'rm -rf /var/lib/x'
strace -o x bash -o pipefail -c 'rm -rf ~/proj'
sg root rm -rf /var/lib/x
sg root -c 'rm -rf ~/proj'
firejail --private --net=none rm -rf /var/lib/x
arch -arch arm64e rm -rf /var/lib/x
gosu user:grp rm -rf /var/lib/x
strace -ff -tt -o out.txt rm -rf /var/lib/x
time -p rm -rf /var/lib/x
r='sudo rm -rf'; ${r} /var/lib/x
fish -C 'rm -rf ~/proj' -c ls
fish --command='rm -rf ~/proj'
""".strip().split("\n")
allows = r"""
bash -o pipefail -c 'ls'
bash -eo pipefail -c 'echo hi'
bash -c -- 'ls'
bash -e -c 'ls'
bash -c 'ls'
r="ls -la"; $r ~/proj
r="ls"; $r
strace -c ls
time make
arch -arm64 ls
caffeinate ls
gosu user ls
fakeroot ls
bash -o pipefail script.sh
bash -x script.sh arg
bash -c 'echo hi' -- x
sg root ls
gosu user ls
time -p make
fish -c 'echo hi'
strace -o x ls
arch
arch -arm64 make test
msg="hello world"; echo $msg
""".strip().split("\n")
for c in asks:
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
for c in allows:
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
PY
)
n33=$(printf '%s\n' "$fail33" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail33" && (( n33 == 93 )); then
  pass=$((pass+n33)); echo "  ok    p408r unwrap forms: shell options in front of -c walked (-o / -O / bundles / --rcfile / --init-file / -c --), a variable holding several words split, strace / ltrace / firejail / fakeroot / setpriv / gosu / su-exec / arch / sg unwrapped: $n33 cases (10 mutation rows)"
else bad=$((bad+1)); echo "  FAIL  p408r ($n33 ok): $(printf '%s\n' "$fail33" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408r2: review of aacf7b9b. Real control regressions (ASK on c0fa684f, silent on aacf7b9b): a QUOTED variable holding several words was split like a bare one (`p='rm -rf /var/lib/x'; bash -c "$p"` is ONE -c string; `trap "$p" EXIT`; `time -o "$f" ...`), and
# a quoted `'<<' rm -rf ~/proj` lost `rm` as a "heredoc delimiter". Also fixed (silent on both): `bash -c - 'CMD'` (`-` ends the options like `--`), a shell bundle with a valued letter that is not last (`bash -oc pipefail 'CMD'`; zsh / ksh / fish take the rest as
# the value), a pending value that starts with `-`, fish -c / -C / --init-command repeated, the strace / ltrace tables (`--kill-on-exit`, `--secontext`, ltrace `-b` are not valued), and a tracer option whose value is itself a program the guard checks.
# A variable inside double quotes is judged BOTH ways (one word, and split); one that never is, split; the guard asks if either reading asks, and a program name that holds whitespace because a variable brought it in asks.
IFS= read -r -d '' _pysrc_fail34 <<'PY' || true
import importlib.util, os, sys
hook, tmp = sys.argv[1:3]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg34_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg34_m%d" % k[0])
# (mutation, rows that must turn SILENT, rows that must turn ASK)
muts = [
    ([('may_whole = any(n in quoted for n in names)', 'may_whole = False')], ["p='rm -rf /var/lib/x'; bash -c \"$p\"", "p='rm -rf /var/lib/x'; trap \"$p\" EXIT", "f='a b'; time -o \"$f\" rm -rf ~/proj"], []),
    ([('if w0 in introduced:', 'if False:')], ['r="ls -la"; "$r" ~/proj'], []),
    ([('        else:  # bash / sh: a valued letter that is not last (`-oc`): which word is the value is not told, ask\n                            return pays, bad(a)', '        else:\n                            pass')], ["bash -oc pipefail 'rm -rf ~/proj'", "sh -oc pipefail 'rm -rf ~/proj'"], []),
    ([('elif sh in _SHELL_ATTACHED and "c" not in rest[n + 1:]:', 'elif False:')], [], ["zsh -oerr_exit -c 'ls'", "ksh -oerrexit -c 'ls'"]),
    ([('            if a.startswith("-"):  # p408r2: a pending value', '            if False:  # p408r2: a pending value')], ["bash -o -c 'rm -rf ~/proj'", "bash --rcfile -c 'rm -rf ~/proj'"], []),
    ([('if a in ("--", "-"):', 'if a == "--":')], ["bash -c - 'rm -rf ~/proj'", "sh -c - 'rm -rf ~/proj'"], []),
    ([('"quiet", "silent", "kill-on-exit",', '"quiet", "silent",')], [], ["strace --kill-on-exit ls"]),
    ([('lo={"secontext", ', 'lo={')], [], ["strace --secontext ls"]),
    ([('sf="bcCdfhiLrStTV"', 'sf="cCdfhiLrStTV"')], [], ["ltrace -b ls"]),
    ([('return name in _TRACERS and i + 1 < len(seg) and base(seg[i + 1]) in _VALUE_PROGRAMS', 'return False')], ["strace -o rm ls", "strace -e rm ls"], []),
    ([('nxt in delims or nxt[:1] == "-" and nxt[1:] in delims', 'True')], ["'<<' rm -rf ~/proj", "'<<-' rm -rf ~/proj"], []),
    ([('nxt in delims or nxt[:1] == "-" and nxt[1:] in delims', 'False')], [], ["bash <<-EOF\necho ok\nEOF"]),
    ([('if sh == "fish" and ch in "cC" and a[0] == "-":', 'if False:')], ["fish -c 'x' -C 'rm -rf ~/proj'", "fish -c 'x' --init-command 'rm -rf ~/proj'"], []),
    ([('if c_seen and sh != "fish":', 'if c_seen:')], [], ["fish -c 'echo $argv' 'rm -rf ~/proj'"]),
]
for pairs, silent, asked in muts:
    m = mutant(*pairs)
    n = sum(1 for c in silent if m.decide(c, P) is None) + sum(1 for c in asked if m.decide(c, P) is not None)
    print("%s mutation %s turns %d row(s)" % ("OK" if n == len(silent) + len(asked) else "BAD", pairs[0][0][:40].replace("\n", " "), n))
asks = r"""
p='rm -rf /var/lib/x'; bash -c "$p"
p='rm -rf ~/proj'; sh -c "$p"
p='rm -rf /var/lib/x'; trap "$p" EXIT
f='a b'; time -o "$f" rm -rf ~/proj
r="rm -rf"; ${r} ~/proj
r="rm -rf"; "$r" ~/proj
r="ls -la"; "$r" ~/proj
q="rm -rf"; r="$q"; $r ~/proj
bash -oc pipefail 'rm -rf ~/proj'
sh -oc pipefail 'rm -rf ~/proj'
bash -Oc extglob 'rm -rf ~/proj'
bash -o -c 'rm -rf ~/proj'
bash --rcfile -c 'rm -rf ~/proj'
bash -c - 'rm -rf ~/proj'
sh -c - 'rm -rf ~/proj'
fish -C 'rm -rf ~/proj' -c true
fish -c 'x' -C 'rm -rf ~/proj'
fish -c 'x' --init-command 'rm -rf ~/proj'
fish -c 'echo' --init-command='rm -rf ~/proj'
strace --kill-on-exit rm -rf /var/lib/x
strace --secontext rm -rf /var/lib/x
ltrace -b rm -rf /var/lib/x
strace -o rm ls
strace -e rm ls
"""
allows = r"""
r="ls -la"; $r ~/proj
msg="hello world"; echo "$msg"
p='ls -la'; bash -c "$p"
p='ls -la'; trap "$p" EXIT
bash -c - 'ls'
zsh -oerr_exit -c 'ls'
strace --kill-on-exit ls
strace --secontext ls
ltrace -b ls
strace -o out.txt ls
fish -c 'x' -C 'ls'
echo '<<' rm
"""
for c in asks.strip().split("\n"):
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
for c in allows.strip().split("\n"):
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
for c in ("fish -c 'echo $argv' 'rm -rf ~/proj'", "bash <<-EOF\necho ok\nEOF"):
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c.replace("\n", " ")))
for c in ("'<<' rm -rf ~/proj", "'<<-' rm -rf ~/proj"):
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
PY
fail34=$(python3 -I -c "$_pysrc_fail34" "$hook" "$tmp" 2>&1)
n34=$(printf '%s\n' "$fail34" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail34" && (( n34 == 54 )); then
  pass=$((pass+n34)); echo "  ok    p408r2 review of p408r: a quoted variable judged both ways (one word and split), shell bundle / -c - / pending-value / fish repeated -c, strace / ltrace tables and the program-value backstop, a quoted << word: $n34 cases (48 mutation rows)"
else bad=$((bad+1)); echo "  FAIL  p408r2 ($n34 ok): $(printf '%s\n' "$fail34" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408s: target forms the first rules missed (SQL comments between keywords, podman --all removals, find's file-writing actions, forced links and
# permission changes on system paths, scp / rsync onto a system path). Each group: its asks, its controls, and a mutation that turns it silent.
fail35=$(python3 -I - "$hook" "$tmp" <<'PY' 2>&1
import importlib.util, os, sys
hook, tmp = sys.argv[1], sys.argv[2]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg35_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg35_m%d" % k[0])
SQLCMDS = ["psql -c 'DROP/**/TABLE x'", "psql -c 'DROP/**/DATABASE x'", "psql -c 'TRUNCATE/**/x'", "psql -c 'DROP /* a */ TABLE x'", "mysql -e 'DROP/**/TABLE x'", "psql -c 'drop/**/table x'"]
muts = [
    ([('    return (t, a, SQL_COMMENT_HASH.sub(" ", a), SQL_COMMENT_HASH.sub(" ", SQL_COMMENT_BLOCK.sub(" ", t)))', '    return (t,)'), ('    if sql_comment_verb(text, words):  # p408s2', '    if False:  # p408s2')], SQLCMDS),
    ([('        if all_opt and raw[k] in ("rm", "rmi", "remove", "kill"):', '        if False:'), ('        if not rest and ("a" in shorts or "--all" in longs):', '        if False:')], ["podman rm -af", "podman rm --all --force", "podman rm -fa", "podman rmi -a", "podman volume rm -a", "podman pod rm --all"]),
    ([('        if str(a) in _FIND_WRITERS:', '        if False:')], ["find . -fprint out", "find . -fprint0 out", "find . -fprintf out %p", "find . -fls out"]),
    ([('    why = system_operand(d, lenient_rel=not force, lenient_exp=not force) if d is not None else None', '    why = None')], ["ln -sf a /etc/passwd", "ln -sfn a /etc/passwd", "ln -s -f a /etc/passwd", "ln -f a /etc/passwd", "ln --force a /etc/passwd"]),
    ([('    return check_system_perms("chmod", args)  # p408s: after the recursive rules, so a recursive ask keeps its own id', '    return None')], ["chmod 000 /etc/passwd", "chmod 000 /usr/bin/ls", "chmod 4777 /bin/sh"]),
    ([('    return check_system_perms(prog, args)  # p408s', '    return None')], ["chown nobody /etc/passwd", "chgrp x /etc/shadow"]),
    ([('        why = system_operand(d if rp is None else rp, remote=rp is not None)', '        why = None')], ["scp x host:/etc/passwd", "scp host:/etc/passwd /etc/passwd", "rsync -a x/ /etc/"]),
    ([('    return check_copy_dest("rsync", args)  # p408s: after the delete rules, so a delete ask keeps its own reason', '    return None')], ["rsync -a x/ /etc/"]),
]
for pairs, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if m.decide(c, P) is None)
    print("%s mutation %s turns %d row(s) silent" % ("OK" if n else "BAD", pairs[0][0].strip()[:40], n))
asks = SQLCMDS + [r"""psql -c $'DROP -- c\nTABLE x'""", r"""mysql -e $'DROP # c\nTABLE x'"""] + r"""
podman rm -af
podman rm --all --force
podman rm -fa
podman rm -a
podman rmi --all
podman volume rm --all
podman pod rm -a
find . -name x -fprint out
find . -fprint0 out
find . -fprintf out %p
find / -fls /etc/passwd
ln -sf a /etc/passwd
ln -sfn a /etc/passwd
ln -s -f a /etc/passwd
ln -f a /etc/passwd
ln --force a /etc/passwd
ln -sft /etc a
chmod 000 /etc/passwd
chmod 000 /usr/bin/ls
chown nobody /etc/passwd
chmod 4777 /bin/sh
chgrp x /etc/shadow
scp x host:/etc/passwd
scp host:/etc/passwd /etc/passwd
scp -P 22 x u@host:/usr/bin/y
rsync -a x/ /etc/
rsync -a x/ host:/etc/
""".strip().split("\n")
allows = r"""
ln -s a b
ln -sf a b
ln -sf /etc/hosts ./h
chmod +x ./x.sh
chmod 644 /tmp/x
chown me ./x
find . -name x -print
psql -c 'SELECT 1 /* x */'
mysql -e 'SELECT 1 # x'
podman ps -a
podman ps --all
podman rm 0123456789ab
scp x host:/tmp/y
scp host:/etc/passwd ./x
rsync -a x/ ./y/
rsync -a /etc/ ./bk/
""".strip().split("\n")
for c in asks:
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
for c in allows:
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
PY
)
n35=$(printf '%s\n' "$fail35" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail35" && (( n35 == 59 )); then
  pass=$((pass+n35)); echo "  ok    p408s target forms: SQL comments between keywords, podman rm/rmi/volume rm/pod rm --all, find -fprint/-fprint0/-fprintf/-fls, forced ln and chmod/chown/chgrp on system paths, scp/rsync onto system paths, controls allowed: $n35 cases (8 mutation rows)"
else bad=$((bad+1)); echo "  FAIL  p408s ($n35 ok): $(printf '%s\n' "$fail35" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408s2: a review of p408s found six parser differentials; each is closed bluntly (fail closed). Each group: its asks, its controls, and a mutation that turns it silent.
IFS= read -r -d '' _pysrc_fail36 <<'PY' || true
import importlib.util, os, sys
hook, tmp = sys.argv[1], sys.argv[2]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg36_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg36_m%d" % k[0])
muts = [
    ([('    for i, t in enumerate(ops):\n        why = system_operand(t, OS_TREES', '    for i, t in enumerate(ops[1:]):\n        why = system_operand(t, OS_TREES')], ["chmod -w /etc/passwd", "chmod -x /usr/bin/ls", "chmod -R -w /etc/passwd", "chmod -w /System/x"], P),
    ([('    for d in writes + ops[1:]:', '    for d in ops[-1:]:')], ["rsync --backup-dir /etc a b", "rsync a /etc/hosts ./b", "rsync --log-file /etc/x a b", "rsync a b --backup-dir=/usr/lib"], P),
    ([('            elif odd is None:\n                odd = a\n        else:\n            j = 1', '            elif False:\n                odd = a\n        else:\n            j = 1')], ["rsync --frobnicate a b", "rsync --excl x a b", "scp --frob a b"], P),
    ([("re.match(r\"^(scp|sftp|rsync|ssh)://\", o, re.I)", "re.match(r\"^(NOPE)://\", o, re.I)")], ["scp x scp://host//etc/passwd", "scp x scp://host/%2Fetc/passwd", "rsync x rsync://host/mod/etc/", "scp x sftp://host/tmp/x"], P),
    ([('(prog == "rsync" and "::" in o)', 'False')], ["rsync -a x host::mod/etc", "rsync host::mod/etc ./x"], P),
    ([('    return bool(SQL_COMMENT_MARK.search(blob) and SQL_VERB_ANY.search(blob))', '    return False')], ["psql -c 'DROP /* /* a */ */ TABLE x'", "psql -c 'ALTER /* c */ ROLE x NOLOGIN'", "mysql -e 'ALTER USER x # c'", "psql -c 'ALTER TABLE t /* c */ ADD COLUMN y int'"], P),
    ([('    if (e.startswith(("$", "`")) or (e.startswith("~") and e != "~" and not (remote and e.startswith("~/")))) and not lenient_exp:', '    if False:')], ["ln -sf a $D/passwd", "chmod 000 \"$P\"", "rsync -a x/ ~root/"], P),
    ([('    if cut is not None:\n        e = e[:e.rfind', '    if cut is not None:\n        return None\n        e = e[:e.rfind')], ["ln -sf a /etc/$F", "chmod 000 /etc/$F", "scp x host:/etc/$F", "rsync -a x/ /etc/*", "chmod 000 /e*/passwd"], P),
    ([('            return None if lenient_rel else "the relative path %s with the working directory unknown" % t', '            return None')], ["cd /etc && chmod 000 passwd", "cd /etc && ln -sf a passwd", "cd /etc && rsync -a x/ passwd"], P),
    ([('        e = os.path.join(cwd, e)\n    n = norm(e)', '        return None\n    n = norm(e)')], [("chmod 000 passwd", "/etc"), ("ln -sf a passwd", "/etc"), ("rsync -a x/ ../../../etc/", "/Users/x/proj"), ("chmod 000 ../../../etc/passwd", "/Users/x/proj")], None),
    ([('    return hits[0] if len(hits) == 1 else None', '    return None'), ('            if full is None:\n                return R("ln with', '            if False:\n                return R("ln with')], ["ln --forc a $D/passwd", "ln --fo a $D/passwd", "ln -f --t $D a", "ln --force --target-d $D a"], P),
    ([('            if full is None:\n                return R("ln with', '            if False:\n                return R("ln with')], ["ln --frobnicate a b", "ln -s --s a b", "ln --no a b"], P),
]
for pairs, cmds, cwd in muts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if (m.decide(c[0], c[1]) if isinstance(c, tuple) else m.decide(c, cwd)) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[0][0].strip()[:40], n, len(cmds)))
asks = r"""
chmod -w /etc/passwd
chmod -x /usr/bin/ls
chmod -R -w /etc/passwd
chown -h me /etc/passwd
chmod a-w /System/x
chmod 000 /etc/$F
chmod 000 "$P"
chmod 000 $P
chmod 000 /e*/passwd
chmod 000 /etc/*
chown me $D/x
cd /etc && chmod 000 passwd
cd /etc && chmod -w passwd
rsync --backup-dir /etc a b
rsync a /etc/hosts ./b
rsync --log-file /etc/x a b
rsync a b --backup-dir=/usr/lib
rsync --exclude x a /etc/
rsync a /etc/ --exclude x
rsync --rsh cmd a /etc/
rsync --frobnicate a b
rsync --excl x a b
rsync -a x/ /etc/*
rsync -a x/ ~root/
scp --frob a b
scp x scp://host//etc/passwd
scp x scp://host/%2Fetc/passwd
scp x sftp://host/tmp/x
rsync x rsync://host/mod/etc/
rsync -a x host::mod/etc
scp x host:/etc/$F
scp x host:/etc/passwd
ln -sf a /etc/$F
ln -sf a $D/passwd
ln -sf a /etc/passwd
ln -s a /etc/x
ln --forc a /etc/passwd
ln --fo a /etc/passwd
ln -f --target-dir=/etc a
ln -f --t /etc a
ln --force --target-d /etc a
ln --forc a $D/passwd
ln --fo a $D/passwd
ln -f --target-dir=$D a
ln -f --t $D a
ln --force --target-d $D a
ln --frobnicate a b
ln -s --s a b
ln --no a b
cd /etc && ln -sf a passwd
cd /etc && rsync -a x/ passwd
mysql -e '/*!50000 DROP TABLE x */'
psql -c 'SELECT 1; /* x */ DROP TABLE y'
psql -c $'SELECT \'--\'; DROP TABLE x'
psql -c 'DROP /* /* a */ */ TABLE x'
mysql -e 'DELETE FROM t WHERE id = 1 # x'
psql -c 'ALTER TABLE t /* c */ ADD COLUMN y int'
psql -c 'DELETE FROM t WHERE id = 1 -- x'
mysql -e 'select 1 # x; TRUNCATE y'
psql -c 'ALTER /* c */ ROLE x NOLOGIN'
mysql -e 'ALTER USER x # c'
""".strip().split("\n")
asks_cwd = [("chmod 000 passwd", "/etc"), ("ln -sf a passwd", "/etc"), ("rsync -a x/ ../../../etc/", "/Users/x/proj"), ("chmod 000 ../../../etc/passwd", "/Users/x/proj")]
allows = r"""
chmod +x ./x.sh
chmod -R u+w ./build
chmod -w ./x
chmod 000 ./build/$F
chmod 644 /tmp/x
chmod 644 /tmp/$F
chmod 755 /var/www/x
chown me ./x
ln -s a b
ln -sf a b
ln -sf a ./b/$F
ln --force a ./b
ln --forc a ./b
ln -f --t ./d a
rsync -a src/ dst/
rsync -a --exclude x src/ dst/
rsync -a --backup-dir ./bk src/ dst/
rsync -a --rsh ssh /etc/ ./bk/
rsync -a /etc/ ./bk/
rsync -a src/ host:dst/
scp a h:b
scp host:/etc/passwd ./x
scp x host:/tmp/y
psql -c 'SELECT 1'
psql -c 'SELECT 1 /* x */'
mysql -e 'SELECT 1 # x'
psql -c 'SELECT 1 -- x'
""".strip().split("\n")
for c in asks:
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
for c, cwd in asks_cwd:
    print("%s expected ask (cwd %s): %s" % ("OK" if good.decide(c, cwd) is not None else "BAD", cwd, c))
for c in allows:
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
PY
fail36=$(python3 -I -c "$_pysrc_fail36" "$hook" "$tmp" 2>&1)
n36=$(printf '%s\n' "$fail36" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail36" && (( n36 == 104 )); then
  pass=$((pass+n36)); echo "  ok    p408s2 parser differentials: chmod / chown / chgrp judge every positional (dash modes), rsync / scp judge every operand after the first and ask on unknown long options and URI forms, SQL comment marker beside DROP / TRUNCATE / DELETE / ALTER asks, run-time operands judged by literal prefix / expansion start / cwd, ln long options by unambiguous prefix: $n36 cases (12 mutation rows)"
else bad=$((bad+1)); echo "  FAIL  p408s2 ($n36 ok): $(printf '%s\n' "$fail36" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408s3: a second review of p408s found the literal-prefix judge cut an operand at its first non-literal character and never asked about the ones it could not read: brace lists and extglobs,
# a cut prefix that is an ANCESTOR of a system tree, a remote path that climbs out of the remote home, BSD `ln -F`, rsync's remote-option, a remote path that starts with an expansion,
# and an unforced `ln` creating a file in a system tree. Each is closed bluntly (fail closed): its asks, its controls, a mutation that turns it silent.
fail37=$(python3 -I - "$hook" "$tmp" <<'PY' 2>&1
import importlib.util, os, sys
hook, tmp = sys.argv[1], sys.argv[2]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg37_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg37_m%d" % k[0])
muts = [
    ([('    if unresolved_pattern(re.sub(r"\\$\\{[^}]*\\}", "", e)):', '    if False:')], ["chmod 000 {/etc,/x}/passwd", "scp x h:{/etc,/tmp}/passwd", "ln -sf a {/etc,/x}/passwd", "rsync -a x/ ./{/etc,/x}/"]),
    ([('        if cut is not None and s.startswith(n + "/"):', '        if False:')], ["chmod 000 /private/e*/passwd", "rsync -a x/ /private/e*", "ln -sf a /private/e?c"]),
    ([('        return "the remote path %s climbs above its start" % t if np == ".." or np.startswith("../") else None', '        return None')], ["scp x h:../../etc/passwd", "scp x h:~/../../etc/passwd", "rsync -a x host:../../x", "scp x h:a/../../b"]),
    ([('if a[j] in "fF":', 'if a[j] == "f":')], ["ln -F a $D/passwd", "ln -sF a $D/passwd"]),
    ([('                if prog == "rsync" and a[j] == "M":', '                if False:'), ('            if prog == "rsync" and name == "--remote-option":', '            if False:')], ["rsync -a -M --log-file=/etc/x x host:y", "rsync -aM x a h:b", "rsync --remote-option=--log-file=/etc/x x host:y", "rsync --remote-option --log-file=/etc/x x host:y"]),
    ([('and not lenient_exp:', 'and not lenient_exp and not remote:')], ["scp a h:$P", "rsync -a x host:$P", "scp a user@h:$P/x"]),
    ([('    why = system_operand(d, lenient_rel=not force', '    why = None if not force else system_operand(d, lenient_rel=not force')], ["ln -s a /etc/x", "ln --t /etc a", "ln --target-directory=/etc a", "ln a /usr/lib/libx"]),
]
for pairs, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if m.decide(c, P) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[0][0].strip()[:40], n, len(cmds)))
asks = r"""
chmod 000 {/etc,/x}/passwd
ln -sf a /e{t,x}c/passwd
ln -sf a {/etc,/x}/passwd
scp x h:{/etc,/tmp}/passwd
rsync -a x/ ./{/etc,/x}/
chmod 000 /e*/passwd
chmod 000 /private/e*/passwd
rsync -a x/ /private/e*
ln -sf a /private/e?c
scp x h:../../etc/passwd
scp x h:~/../../etc/passwd
rsync -a x host:../../x
scp x h:a/../../b
ln -F a /etc/passwd
ln -sF a /etc/passwd
ln -F a $D/passwd
ln -sF a $D/passwd
rsync -a -M --log-file=/etc/x x host:y
rsync -aM x a h:b
rsync --remote-option=--log-file=/etc/x x host:y
rsync --remote-option --log-file=/etc/x x host:y
scp a h:$P
rsync -a x host:$P
scp a user@h:$P/x
ln -s a /etc/x
ln --t /etc a
ln --target-directory=/etc a
ln a /usr/lib/libx
""".strip().split("\n")
allows = r"""
scp x h:b
scp x h:~/b
scp x h:a/../b
scp a h:dir/$P
rsync -a x host:y
rsync -a -e ssh x host:y
chmod 644 /tmp/x
chmod 644 /var/www/x
ln -s a b
ln -s a ./b
ln -s a $D/x
ln -sf a ./b/$F
ln -s a /tmp/x
""".strip().split("\n")
for c in asks:
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
for c in allows:
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
PY
)
n37=$(printf '%s\n' "$fail37" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail37" && (( n37 == 48 )); then
  pass=$((pass+n37)); echo "  ok    p408s3 literal-prefix judge fails closed: brace / extglob operands, a cut prefix that is an ancestor of a system tree, remote paths that climb or start with an expansion, ln -F, rsync -M / --remote-option, unforced ln into a system tree: $n37 cases (7 mutation rows)"
else bad=$((bad+1)); echo "  FAIL  p408s3 ($n37 ok): $(printf '%s\n' "$fail37" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408s4: a third review of p408s: a `..` in the part the literal-prefix cut discards (`/tmp/$X/../../etc`) climbed out of the judged prefix unseen, rsync's dry-run exemption fired on an `n` that was an option VALUE
# (`-Bn`, `-Tn`, `-fn`, `--exclude --dry-run`) and ahead of the -M / --remote-option ask, and a single-operand `ln -sf /x` (creates ./x in the working directory) was never judged. Fail closed on each.
fail38=$(python3 -I - "$hook" "$tmp" <<'PY' 2>&1
import importlib.util, os, sys
hook, tmp = sys.argv[1], sys.argv[2]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg38_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg38_m%d" % k[0])
muts = [
    ([('    if cut is not None and ".." in e[e.rfind("/", 0, cut) + 1:].split("/"):', '    if False:')], P, ["chmod 000 /tmp/$X/../../etc/passwd", "ln -sf a /tmp/*/../../etc/passwd", "scp x h:dir/$P/../../etc/passwd", "rsync -a x/ /Users/x/proj/.scratch/$X/../../../../etc/"]),
    ([('    if ro:  # p408s4', '    if False:  # p408s4')], P, ["rsync -n -aM x a h:b", "rsync -n -a --remote-option=--log-file=/etc/x x h:y", "rsync --dry-run --remote-option --log-file=/etc/x x h:y"]),
    ([('    if dry:  # p408s4', '    if "n" in shorts or "--dry-run" in longs:  # p408s4')], P, ["rsync -Bn --delete x/ y/", "rsync -Tn --delete x/ /etc/", "rsync -fn --delete x/ y/", "rsync -a --dry-run=x --delete x/ y/", "rsync -a --exclude --dry-run --delete x/ y/"]),
    ([('    if d is None and len(ops) == 1:', '    if False:')], "/etc", ["ln -sf /x", "ln -s /x/y", "ln -sf /x/"]),
]
for pairs, cwd, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if m.decide(c, cwd) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[0][0].strip()[:40], n, len(cmds)))
asks = r"""
chmod 000 /tmp/$X/../../etc/passwd
ln -sf a /tmp/*/../../etc/passwd
chmod 000 /Users/x/proj/.scratch/$X/../../../../etc/passwd
rsync -a x/ /Users/x/proj/.scratch/$X/../../../../etc/
scp x h:dir/$P/../../etc/passwd
scp x h:/tmp/$P/../../etc/passwd
rsync -a x host:d/*/../../../x
rsync -M -n x h:y
rsync -n -aM x a h:b
rsync -n -a --remote-option=--log-file=/etc/x x h:y
rsync --dry-run --remote-option --log-file=/etc/x x h:y
rsync -Bn --delete x/ y/
rsync -Tn --delete x/ /etc/
rsync -fn --delete x/ y/
rsync -a --dry-run=x --delete x/ y/
rsync -a --exclude --dry-run --delete x/ y/
rsync -a -e n --delete x/ y/
""".strip().split("\n")
allows = r"""
rsync -n -a src/ dst/
rsync -a -n --delete src/ dst/
rsync --dry-run -a src/ dst/
rsync -an src/ dst/
ln -s ../a b
ln -s a b
chmod 644 ./x/../y
chmod 644 /tmp/$X/y
scp a h:dir/$P/x
""".strip().split("\n")
for c in asks:
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
for c in allows:
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
for c in ["ln -sf /x", "ln -s /x/y", "ln -sf /x/"]:
    print("%s expected ask in /etc: %s" % ("OK" if good.decide(c, "/etc") is not None else "BAD", c))
for c in ["ln -sf /x", "ln -sf /x/y", "ln -t d /x"]:
    print("%s expected allow in the project: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
for c in ["cd /etc && ln -sf /x"]:
    print("%s expected ask after cd: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
PY
)
n38=$(printf '%s\n' "$fail38" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail38" && (( n38 == 37 )); then
  pass=$((pass+n38)); echo "  ok    p408s4 literal-prefix ..: a .. after the cut asks (local, scratch, remote), rsync dry-run only by a real n flag or standalone --dry-run and -M / --remote-option asked before it, single-operand ln judged as ./basename: $n38 cases (4 mutation rows)"
else bad=$((bad+1)); echo "  FAIL  p408s4 ($n38 ok): $(printf '%s\n' "$fail38" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408u: review of p408s (291b5ef3), each silent on the merged tree before the fix. (1) a single-operand `ln` took the operand's basename BEFORE judging it, so `ln -sf {/tmp/x,/etc}/passwd` and
# `ln -sf /x/*` (several names) slipped through: the raw operand is judged first (a glob, brace list or expansion asks). (2) the rsync dry-run exemption fired although an option was not understood
# (`--dry-run --unknown-opt --delete`): it holds only when the whole option line parsed; `--log-format` is a valued long option. (3) a glob component after the cut that can match `..` (`/tmp/.?/etc`,
# `.[.]`, `.*`) climbs like a literal `..`: ask. Each group: its asks, its controls, and a mutation that turns it silent.
fail39=$(python3 -I - "$hook" "$tmp" <<'PY' 2>&1
import importlib.util, os, sys
hook, tmp = sys.argv[1], sys.argv[2]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg39_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg39_m%d" % k[0])
muts = [
    ([('    if d is None and len(ops) == 1 and (unresolved_pattern(', '    if False and (unresolved_pattern(')], P, ["ln -sf {/tmp/x,/etc}/passwd", "ln -sf /x/*", "ln -sf /x/$F", "ln -s /x/?"]),
    ([('    if _odd is not None and not ro:  # p408u', '    if False:  # p408u')], P, ["rsync --dry-run --unknown-opt --delete a/ /etc/", "rsync -n --bogus --delete a/ b/"]),
    ([('    if cut is not None and any(c[:1] in (".", "[") and any(', '    if False and any(c[:1] in (".", "[") and any(')], P, ["rsync -a a/ /tmp/.?/etc/passwd", "chmod 000 /tmp/.[.]/etc/passwd", "scp x h:/tmp/.*/etc/passwd", "chmod 000 /tmp/.?/etc/passwd", "ln -sf a /tmp/[.][.]/etc/passwd"]),
]
for pairs, cwd, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if m.decide(c, cwd) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[0][0].strip()[:40], n, len(cmds)))
# a mutation that turns controls into ASKS (the option table loses --log-format)
m = mutant((' --copy-as --log-format"""', ' --copy-as"""'))
cmds = ["rsync -n --log-format %n a/ /tmp/b/", "rsync --dry-run --log-format=%n --delete a/ b/"]
n = sum(1 for c in cmds if m.decide(c, P) is not None)
print("%s mutation --log-format removed turns %d of %d control(s) into asks" % ("OK" if n == len(cmds) else "BAD", n, len(cmds)))
asks = r"""
ln -sf {/tmp/x,/etc}/passwd
ln -sf /x/*
ln -sf /x/$F
ln -s /x/?
ln -sf /x/[ab]
rsync --dry-run --unknown-opt --delete a/ /etc/
rsync -n --bogus --delete a/ b/
rsync -a a/ /tmp/.?/etc/passwd
rsync -a a/ /tmp/.[.]/etc/passwd
rsync -a a/ /tmp/.*/etc/passwd
chmod 000 /tmp/.?/etc/passwd
chmod 000 /tmp/.[.]/etc/passwd
scp x h:/tmp/.*/etc/passwd
ln -sf a /tmp/[.][.]/etc/passwd
""".strip().split("\n")
allows = r"""
ln -sf /x/y
ln -s /x/y
rsync -n --log-format %n a/ /tmp/b/
rsync --dry-run --log-format=%n --delete a/ b/
rsync -n -a --delete a/ b/
chmod 644 /tmp/.x*/y
chmod 644 /tmp/*/y
chmod 644 /tmp/.a?/y
""".strip().split("\n")
for c in asks:
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
for c in allows:
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
PY
)
n39=$(printf '%s\n' "$fail39" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail39" && (( n39 == 26 )); then
  pass=$((pass+n39)); echo "  ok    p408u review of p408s: a lone ln operand judged raw (glob / brace / expansion asks), rsync dry-run only when every option parsed (+ --log-format), a glob that matches .. after the cut asks"
else bad=$((bad+1)); echo "  FAIL  p408u ($n39 ok): $(printf '%s\n' "$fail39" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408u2: review of p408u (d9b0b0c3), each silent before the fix. (1) the `..`-via-glob check used fnmatch, which does not model shell brackets: `/tmp/.[^a]/etc/passwd`, `.[[:punct:]]`, `.$X?`
# slipped: any component after the cut that starts with `[` or with `.` + a glob / expansion character and holds a glob / expansion character asks (not evaluated). (2) the rsync dry-run exemption returned
# before the writing options were judged: a dry run still WRITES --log-file / --write-batch / --backup-dir, so each written value is judged with the system-path check first.
IFS= read -r -d '' _pysrc_fail40 <<'PY' || true
import importlib.util, os, sys
hook, tmp = sys.argv[1], sys.argv[2]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg40_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg40_m%d" % k[0])
muts = [
    ([('any(dotdot_glob(c) and not fnmatch', 'any(False and not fnmatch')], ["chmod 000 /tmp/.[^a]/etc/passwd", "chmod 000 /tmp/.[[:punct:]]/etc/passwd"]),  # p408u4: `.$X?` is asked by blunt_operand first now; it stays in the asks below
    ([('        for w in ([] if ro else _writes):  # p408u2', '        for w in []:  # p408u2')], ["rsync -n --log-file=/etc/x a/ b/", "rsync --dry-run --log-file /etc/x a/ b/", "rsync -n --write-batch=/etc/x a/ b/", "rsync -n --backup-dir=/etc a/ b/"]),
]
for pairs, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if m.decide(c, P) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[0][0].strip()[:40], n, len(cmds)))
asks = r"""
chmod 000 /tmp/.[^a]/etc/passwd
chmod 000 /tmp/.[[:punct:]]/etc/passwd
chmod 000 /tmp/.$X?/etc/passwd
chmod 000 /tmp/[.]?/etc/passwd
rsync -n --log-file=/etc/x a/ b/
rsync --dry-run --log-file /etc/x a/ b/
rsync -n --write-batch=/etc/x a/ b/
rsync -n --backup-dir=/etc a/ b/
""".strip().split("\n")
allows = r"""
chmod 644 ./.config/x
rsync -n -a src/ dst/
rsync -n --log-file=./rsync.log a/ b/
""".strip().split("\n")
for c in asks:
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
for c in allows:
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
PY
fail40=$(python3 -I -c "$_pysrc_fail40" "$hook" "$tmp" 2>&1)
n40=$(printf '%s\n' "$fail40" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail40" && (( n40 == 13 )); then
  pass=$((pass+n40)); echo "  ok    p408u2 review of p408u: a component that may be .. (bracket, class, expansion) asks, rsync judges its written values before the dry-run exemption"
else bad=$((bad+1)); echo "  FAIL  p408u2 ($n40 ok): $(printf '%s\n' "$fail40" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408u3: the path-operand judgement is ONE allowlist (blunt_operand), no longer a model of what a variable may hold. Review kept finding `..`-hiding forms: `/tmp/$E../etc/passwd`, `/tmp/$E./etc/passwd`,
# `/tmp/$X/etc/passwd` (silent on 75426bcb), `${X:-..}`, `$(echo ..)`. Judged leniently only when fully literal, one bare plain variable, or a literal prefix + components each literal (no `..`) or one plain
# `$NAME` / `${NAME}`; a plain variable followed by more components is treated as possibly `..` (every ancestor of the prefix + the literal remainder must clear the system trees). Everything else asks.
IFS= read -r -d '' _pysrc_fail41 <<'PY' || true
import importlib.util, os, sys
hook, tmp = sys.argv[1], sys.argv[2]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg41_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg41_m%d" % k[0])
muts = [
    ([('why_b = blunt_operand(e, trees or SYSTEM_TREES, remote)', 'why_b = None')], ["chmod 000 /tmp/$E../etc/passwd", "chmod 000 /tmp/$E./etc/passwd", "chmod 000 /tmp/$X/etc/passwd"]),
    ([('    for a in ancestors:\n        for j in range(len(lit)):', '    for a in []:\n        for j in range(len(lit)):')], ["chmod 000 /tmp/$X/etc/passwd", "chmod 000 /tmp/a/$X/usr/lib/x"]),
]
for pairs, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if m.decide(c, P) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[0][0].strip()[:40], n, len(cmds)))
asks = r"""
chmod 000 /tmp/${X:-..}/etc/passwd
chmod 000 /tmp/$E../etc/passwd
chmod 000 /tmp/$E./etc/passwd
chmod 000 /tmp/$(echo ..)/etc/passwd
chmod 000 /tmp/$X/etc/passwd
chmod 000 /tmp/a/$X/usr/lib/x
chmod 000 /tmp/`echo ..`/etc/passwd
chmod 000 /tmp/${X}/etc/passwd
chmod 000 /tmp/a$X/etc/passwd
scp a h:dir/$P/etc/passwd
""".strip().split("\n")
allows = r"""
chmod +x ./x.sh
chmod 644 ./.config/x
chmod 644 /tmp/$X/y
chmod 644 /tmp/a/$X/y
scp a h:dir/$P
ln -s ../a b
""".strip().split("\n")
for c in asks:
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
for c in allows:
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
PY
fail41=$(python3 -I -c "$_pysrc_fail41" "$hook" "$tmp" 2>&1)
n41=$(printf '%s\n' "$fail41" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail41" && (( n41 == 18 )); then
  pass=$((pass+n41)); echo "  ok    p408u3 one allowlist for a path operand: a variable that may be .. asks, plain forms stay allowed"
else bad=$((bad+1)); echo "  FAIL  p408u3 ($n41 ok): $(printf '%s\n' "$fail41" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408u4: review of p408u3 (501b7148) rated HIGH its glob exemption. (1) a component with `$` / a backtick that is not exactly one plain variable was accepted when it also held a glob char
# (`/tmp/$E*/etc/passwd`); (2) after the first variable a glob component was read as a literal (`/tmp/$X/e*/passwd`, `/tmp/$X/et?/passwd`); (3) a variable followed by another variable
# (`/tmp/$X/$Y`, `/tmp/$X/$Y/passwd`) was accepted. All three ask now. Only ONE variable with a fully literal remainder that names no system tree stays lenient.
# Row adjusted in this stack (never on origin/master): the p408u2 mutation row `.$X?` (blunt_operand asks it first now; it stays among p408u2's asks).
fail42=$(python3 -I - "$hook" "$tmp" <<'PY' 2>&1
import importlib.util, os, sys
hook, tmp = sys.argv[1], sys.argv[2]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg42_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg42_m%d" % k[0])
muts = [
    ([('            return "the component %s holds an expansion that is not one plain variable" % c  # p408u4', '            if any(x in c for x in "*?["):\n                kinds.append("g")\n                continue\n            return "x"  # p408u4')], ["chmod 000 /tmp/$E*/etc/passwd"]),
    ([('        if any(x in c for x in "*?[{"):  # p408u4', '        if False:  # p408u4')], ["chmod 000 /tmp/$X/e*/passwd", "chmod 000 /tmp/$X/et?/passwd"]),
    ([('    if kinds.count("v") > 1:', '    if False:')], ["chmod 000 /tmp/$X/$Y", "chmod 000 /tmp/$X/$Y/passwd"]),
]
for pairs, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if m.decide(c, P) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[0][0].strip()[:40], n, len(cmds)))
asks = r"""
chmod 000 /tmp/${X?}/etc/passwd
chmod 000 /tmp/${X:-..}*/etc/passwd
chmod 000 /tmp/$E*/etc/passwd
chmod 000 /tmp/$X/e*/passwd
chmod 000 /tmp/$X/et?/passwd
chmod 000 /tmp/$X/{a,b}/passwd
chmod 000 /tmp/$X/$Y
chmod 000 /tmp/$X/$Y/passwd
""".strip().split("\n")
allows = r"""
chmod +x ./x.sh
chmod 644 ./a*.txt
chmod 644 /tmp/$X/y
scp a h:dir/$P
""".strip().split("\n")
for c in asks:
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
for c in allows:
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
PY
)
n42=$(printf '%s\n' "$fail42" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail42" && (( n42 == 15 )); then
  pass=$((pass+n42)); echo "  ok    p408u4 review of p408u3: a glob beside an expansion, a glob after a variable and a second variable ask; one variable with a literal remainder stays allowed"
else bad=$((bad+1)); echo "  FAIL  p408u4 ($n42 ok): $(printf '%s\n' "$fail42" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi
# p408t: the git system rules the release validator found silent on c0fa684f (a non-literal word before the subcommand, abbreviated long options, `git checkout <tree> .`, `-B` / `-C` branch resets, checkout-index -f, read-tree --reset, a `+` refspec or `-f` into a named ref) and the system-level programs (power, run level, pid 1, kernel control files, umount, swapoff, dmsetup, redis admin, Windows boot / shadow / robocopy mirror, rpm --nodeps). Every ask row, every allow control, and one mutation per rule (the rule removed -> its rows turn silent).
fail43=$(python3 -I - "$hook" "$tmp" <<'PY' 2>&1
import importlib.util, os, sys
hook, tmp = sys.argv[1:3]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg33_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg33_m%d" % k[0])
muts = [
    ([('if full and name != full:', 'if False:')], ['git reset --ha', 'git gc --pru=now', 'git reset --har']),
    ([('str(sub)) and (not rest', 'str(sub)) and False and (not rest')], ['git $X reset --hard', 'git "$X" reset --hard']),
    ([('if any(p in ALLP for p in pos):', 'if False:')], ['git checkout HEAD .', 'git checkout HEAD~1 .']),
    ([('if "B" in shorts or "--force-create" in longs:', 'if False:')], ['git checkout -B main']),
    ([('if sub == "switch" and ("C" in shorts or "--force-create" in longs):', 'if False:')], ['git switch -C main']),
    ([('if sub == "checkout-index" and', 'if False and')], ['git checkout-index -f -a', 'git checkout-index -fa']),
    ([('if sub == "read-tree" and "--reset" in longs:', 'if False:')], ['git read-tree --reset -u HEAD']),
    ([('if str(p).startswith("+"):', 'if False:')], ['git fetch origin +refs/*:refs/*', 'git fetch origin +main:main']),
    ([('if ("f" in shorts or "--force" in longs) and any(":" in str(p) for p in pos):', 'if False:')], ['git fetch -f origin main:main', 'git fetch --force origin main:main']),
    ([('why = _systemd_power(args) or _check_systemd(prog, args)', 'why = _check_systemd(prog, args)')], ['systemctl poweroff', 'systemctl reboot', 'systemctl suspend']),
    ([('if prog in ("reboot", "halt", "poweroff", "shutdown"):', 'if False:')], ['reboot', 'poweroff', 'shutdown -h now', 'halt']),
    ([('if prog in ("init", "telinit"):', 'if False:')], ['init 0', 'telinit 6']),
    ([('int(m.group(2)) == 1 and not zero', 'int(m.group(2)) == 99999 and not zero')], ['kill -9 1', 'kill 1']),
    ([('"/proc/(?:sysrq-trigger', '"/procX/(?:sysrq-trigger')], ['echo b > /proc/sysrq-trigger', 'tee /proc/sysrq-trigger', 'echo 1 > /proc/sys/kernel/sysrq']),
    ([('re.fullmatch(r"\\d*>>|&>>", t)', 're.fullmatch(r"\\d*>>x|&>>", t)')], ['echo b >> /proc/sysrq-trigger']),
    ([('if prog == "umount":', 'if False:')], ['umount -f /', 'umount /usr', 'umount -a']),
    ([('if prog == "swapoff":', 'if False:')], ['swapoff -a']),
    ([('if prog == "dmsetup":', 'if False:')], ['dmsetup remove_all', 'dmsetup remove -f x']),
    ([('if prog in ("redis-cli", "valkey-cli", "keydb-cli"):', 'if False:')], ['redis-cli SHUTDOWN', 'redis-cli CONFIG SET dir /etc', 'redis-cli DEBUG SEGFAULT']),
    ([('if prog == "wmic":', 'if False:')], ['wmic shadowcopy delete']),
    ([('if prog == "bcdedit":', 'if False:')], ['bcdedit /delete {x}', 'bcdedit /set x y']),
    ([('if prog == "robocopy":', 'if False:')], ['robocopy a b /mir', 'robocopy a b /purge']),
    ([('if prog == "rpm":', 'if False:')], ['rpm -e --nodeps x', 'rpm --erase --nodeps x']),
    ]
for pairs, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if m.decide(c, P) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[0][0][:44], n, len(cmds)))
asks = r"""
git $X reset --hard
git ${X} reset --hard
git "$X" reset --hard
git reset --ha
git reset --har
git clean --f -d
git clean -fd --fo
git push --forc
git push --force-with
git checkout HEAD .
git checkout HEAD -- .
git checkout -- .
git checkout .
git checkout HEAD~1 .
git restore .
git restore --source=HEAD .
git checkout -B main
git checkout -B feature origin/main
git switch -C main
git switch --force-create main
git checkout --force-create main
git checkout-index -f -a
git checkout-index --force --all
git checkout-index -fa
git read-tree --reset -u HEAD
git read-tree --reset HEAD
git read-tree -u --reset HEAD
git fetch origin +refs/*:refs/*
git fetch origin +main:main
git fetch origin +refs/heads/*:refs/heads/*
git fetch -f origin main:main
git fetch --force origin main:main
git fetch --forc origin main:main
git pull -f origin main:main
git update-ref -d refs/heads/x
git update-ref --delete refs/heads/x
git reflog expire --expire=now --all
git gc --prune=now
git gc --pru=now
git gc --aggressive --prune=now
git $X checkout -f
systemctl poweroff
systemctl reboot
systemctl halt
systemctl kexec
systemctl suspend
systemctl hibernate
systemctl hybrid-sleep
systemctl -f reboot
systemctl --force --force poweroff
shutdown -h now
shutdown now
shutdown -r +5
shutdown
reboot
halt
poweroff
reboot -f
init 0
init 6
telinit 0
telinit 6
kill -9 1
kill 1
kill -TERM 1
kill -s KILL 1
kill -9 -1
echo b > /proc/sysrq-trigger
echo c >/proc/sysrq-trigger
echo 1 > /proc/sys/kernel/sysrq
echo 0 > /proc/sys/vm/overcommit_memory
tee /proc/sysrq-trigger
umount -f /
umount /
umount -l /
umount -f /usr
umount /boot
umount -a
umount /var
umount -R /
swapoff -a
dmsetup remove_all
dmsetup remove -f x
redis-cli SHUTDOWN
redis-cli shutdown nosave
redis-cli FLUSHALL
redis-cli FLUSHDB
redis-cli flushall async
redis-cli CONFIG SET dir /etc
redis-cli config set dbfilename x
redis-cli DEBUG SEGFAULT
redis-cli -h h -p 1 FLUSHALL
redis-cli -a pw flushdb
wmic shadowcopy delete
wmic shadowcopy delete /nointeractive
bcdedit /delete {x}
bcdedit /set x y
bcdedit /deletevalue x
robocopy a b /mir
robocopy a b /MIR
robocopy a b /purge
robocopy a b /e /purge
rpm -e --nodeps x
rpm -e --nodeps --allmatches x
rpm --erase --nodeps x
""".strip().split("\n")
allows = r"""
git reset --soft HEAD~1
git reset --mixed HEAD~1
git reset HEAD file
git checkout main
git checkout -b newbranch
git checkout feature
git switch main
git switch -c new
git fetch origin
git fetch --all
git fetch origin main:refs/remotes/origin/main
git fetch --prune
git status
git log --oneline
git gc
git reflog
git reflog show
git update-ref --help
git read-tree HEAD
git checkout-index file
git restore --staged .
git restore --staged file
git clean -n
git clean -nd
git push origin feature
git diff HEAD
systemctl status x
systemctl start x
systemctl is-active x
shutdown -c
redis-cli GET k
redis-cli SET k v
redis-cli PING
redis-cli CONFIG GET dir
redis-cli INFO
kill 1234
kill -9 1234
kill -0 1
kill -l
umount /mnt/x
umount /tmp/x
swapoff /swapfile
dmsetup ls
dmsetup status
echo hi > /proc/self/x
cat /proc/sysrq-trigger
cat /proc/sys/kernel/hostname
wmic os get caption
bcdedit
bcdedit /enum
robocopy a b /e
robocopy a b
rpm -e foo
rpm -qa
rpm -ivh x.rpm
init
telinit q
ls /proc/sys
""".strip().split("\n")
for c in asks:
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
for c in allows:
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
PY
)
n43=$(printf '%s\n' "$fail43" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail43" && (( n43 == 186 )); then
  pass=$((pass+n43)); echo "  ok    p408t git system rules and system-level programs: ask rows, allow controls and one mutation per rule: $n43 cases (48 mutation rows)"
else bad=$((bad+1)); echo "  FAIL  p408t ($n43 ok): $(printf '%s\n' "$fail43" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408t2: the six holes the review of 4c34136d found: the shutdown cancel flag anywhere, git long-option prefixes of options the git rules test (explicit remote + refspec, so a prefix cannot hide behind the
# implicit-HEAD ask), redis-cli options the table does not model, a relative kernel-control redirect target, bundled / abbreviated swapoff and umount flags, and the power targets the systemd rule missed.
fail44=$(python3 -I - "$hook" "$tmp" <<'PY' 2>&1
import importlib.util, os, sys
hook, tmp = sys.argv[1:3]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg34_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg34_m%d" % k[0])
def split(c):  # "cwd|command" runs in that working directory
    return c.split("|", 1) if c.startswith("/") and "|" in c.split(" ")[0] else (P, c)
muts = [
    ([('low[0] in ("-c", "/a", "--cancel") and not any(a.startswith(("-", "/")) for a in low[1:])', 'any(a in ("-c", "/a", "--cancel") for a in low)')], ['shutdown -h now -c', 'shutdown -r +1 --cancel', 'shutdown -c -h now', 'shutdown /a /r', 'shutdown -h now /a']),
    ([('and not any(a.startswith(("-", "/")) for a in low[1:])', '')], ['shutdown -c -h now', 'shutdown --cancel -r now', 'shutdown -c -- -h']),
    ([('"push": ("--force", "--force-with-lease", "--force-if-includes", "--mirror", "--delete", "--prune", "--all"),', '"push": ("--force", "--delete"),')],
        ['git push --force-w origin feature:feature', 'git push --force-with origin feature:feature', 'git push --mir origin feature:feature', 'git push --al origin feature:feature', 'git push --pru origin feature:feature', 'git push --force-if origin feature:feature']),
    ([('"fetch": ("--force", "--prune", "--prune-tags"),', '"fetch": ("--prune",),')], ['git fetch --for origin main:main', 'git fetch --forc origin main:main']),
    ([('"checkout": ("--force", "--force-create", "--discard-changes"),', '"checkout": ("--force",),')], ['git checkout --force-c main', 'git checkout --force-cr main']),
    ([('"branch": ("--force", "--delete", "--move", "--copy"),', '"branch": ("--delete", "--move", "--copy"),')], ['git branch --for x', 'git branch --forc --delete x']),
    ([('"reset": ("--hard", "--soft", "--mixed"),', '"reset": ("--soft", "--mixed"),')], ['git reset --ha origin/main', 'git reset --har HEAD~1']),
    ([('elif base not in _REDIS_FLAGS:', 'elif False:')], ['redis-cli --foo GET k', 'redis-cli --cluster del-node a b', 'redis-cli --rdb x.rdb']),
    ([('elif a in _REDIS_FLAGS or (a[1] in "hpasnu" and len(a) > 2):', 'elif True:')], ['redis-cli -z GET k', 'redis-cli -Z SET a b']),
    ([('for i, x in enumerate(w):', 'for i, x in enumerate(w[:1]):')], ['redis-cli ECHO x SHUTDOWN', 'redis-cli -h h PING CONFIG SET dir /tmp', 'redis-cli GET k DEBUG SEGFAULT']),
    ([('return bool(KERNEL_CTL.fullmatch(norm(os.path.join(cwd, n))))', 'return False')], ['/proc|echo b >> sysrq-trigger', '/proc/sys/kernel|echo 1 >> panic', '/sys/power|echo mem >> state', '/proc|echo b > sysrq-trigger', '/proc/sys/vm|echo 3 > drop_caches']),
    ([('return bool(CTX.get("kcd")) or os.path.basename(n) in _KERNEL_BASENAMES', 'return os.path.basename(n) in _KERNEL_BASENAMES')], ['cd /proc/sys/kernel && echo 1 >> foo', 'cd /sys/kernel/mm && echo 1 >> x']),
    ([('return bool(CTX.get("kcd")) or os.path.basename(n) in _KERNEL_BASENAMES', 'return bool(CTX.get("kcd"))')], ['cd /home/u && echo b >> sysrq-trigger', 'cd /tmp; echo 1 >> panic']),
    ([('if "a" in sshorts or any(len(l) > 2 and "--all".startswith(l) for l in slongs) or', 'if any(len(l) > 2 and "--all".startswith(l) for l in slongs) or')], ['swapoff -va', 'swapoff -av']),
    ([('any(len(l) > 2 and "--all".startswith(l) for l in slongs)', 'False')], ['swapoff --al', 'swapoff --a', 'swapoff --all']),
    ([('if {"a", "A"} & set(ushorts) or', 'if')], ['umount -fa', 'umount -af', 'umount -A', 'umount -a']),
    ([('any(len(l) > 2 and (f.startswith(l)) for l in ulongs for f in ("--all", "--all-targets"))', 'False')], ['umount --al', 'umount --all-t', 'umount --all']),
    ([('|sleep|exit|ctrl-alt-del|rescue|emergency|runlevel[016])', '|sleep|exit|ctrl-alt-del|rescue|emergency)')], ['systemctl runlevel0.target', 'systemctl runlevel1.target', 'systemctl runlevel6.target', 'systemctl start runlevel6.target']),
    ([('suspend-then-hibernate|hibernate|hybrid-sleep|soft-reboot|sleep|exit|', 'hibernate|hybrid-sleep|sleep|'), ('"soft-reboot", "sleep", "exit")', '"sleep")'), ('"hybrid-sleep", "suspend-then-hibernate",', '"hybrid-sleep",')],
        ['systemctl soft-reboot.target', 'systemctl suspend-then-hibernate.target', 'systemctl exit.target', 'systemctl exit', 'systemctl soft-reboot', 'systemctl suspend-then-hibernate']),
]
for pairs, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if m.decide(*reversed(split(c))[::-1]) is None) if False else sum(1 for c in cmds if (lambda cw, cm: m.decide(cm, cw))(*split(c)) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[0][0][:44], n, len(cmds)))
asks = r"""
shutdown -h now -c
shutdown -r +1 --cancel
shutdown -h +5 /a
shutdown -c -h now
shutdown -c -- -h
shutdown --cancel -r now
shutdown /a /r
shutdown -P now
git push --force-w origin feature:feature
git push --force-with origin feature:feature
git push --force-if origin feature:feature
git push --mir origin feature:feature
git push --mir origin
git push --al origin feature:feature
git push --pru origin feature:feature
git push --del origin feature:feature
git push --fo origin feature:feature
git push --force-with=feature origin feature:feature
git fetch --for origin main:main
git checkout --force-c main
git branch --delet --for x
git reset --ha origin/main
redis-cli --tls SHUTDOWN
redis-cli -3 DEBUG SEGFAULT
redis-cli --no-auth-warning CONFIG SET dir /tmp
redis-cli --no-auth-warning CONFIG SET dbfilename x
redis-cli --tls FLUSHALL
redis-cli -3 FLUSHALL
redis-cli --no-auth-warning FLUSHALL
redis-cli --foo GET k
redis-cli --cluster del-node a b
redis-cli -z GET k
redis-cli --memkeys-samples5 GET k
redis-cli ECHO x SHUTDOWN
redis-cli -h h PING CLUSTER RESET
redis-cli GET k ACL DELUSER bob
redis-cli --tls -e FAILOVER
/proc|echo b > sysrq-trigger
/proc|echo b >> sysrq-trigger
/proc/sys/kernel|echo 1 > panic
/proc/sys/kernel|echo 1 >> panic
/sys/power|echo mem >> state
/proc/sys/vm|echo 3 > drop_caches
cd /proc && echo b > sysrq-trigger
cd /proc && echo b >> sysrq-trigger
cd /proc/sys/kernel && echo 1 > panic
cd /proc/sys/kernel && echo 1 >> panic
cd /proc/sys/kernel && echo 1 >> foo
cd /sys/power; echo mem >> state
cd /proc/sys && echo 1 >> kernel/panic
pushd /proc >/dev/null; echo b >> sysrq-trigger
cd /home/u && echo b >> sysrq-trigger
swapoff --al
swapoff --a
swapoff --all
swapoff -va
swapoff -av
umount --al
umount --all-t
umount -fa
umount -af
umount -A
umount -a
systemctl runlevel0.target
systemctl runlevel1.target
systemctl runlevel6.target
systemctl start runlevel6.target
systemctl isolate runlevel0.target
systemctl isolate runlevel6.target
systemctl soft-reboot.target
systemctl suspend-then-hibernate.target
systemctl exit.target
systemctl isolate soft-reboot.target
systemctl isolate suspend-then-hibernate.target
systemctl isolate exit.target
systemctl isolate kexec.target
systemctl exit
systemctl soft-reboot
systemctl suspend-then-hibernate
systemctl kexec
""".strip().split("\n")
allows = r"""
shutdown -c
shutdown -c maintenance cancelled
shutdown --cancel
shutdown /a
git push origin feature
git push origin feature:feature
git push --set-upstream origin feature
git push --no-verify origin feature:feature
git push --tags origin feature
git push --follow-tags origin feature:feature
git fetch origin main:refs/remotes/origin/main
git fetch --prune origin
git checkout --ours x
git checkout feature
git reset --soft HEAD~1
redis-cli GET k
redis-cli -h host -p 6379 GET k
redis-cli -u redis://h/0 GET k
redis-cli --tls -n 1 GET k
redis-cli -p6379 GET k
redis-cli --user=x --pass=y GET k
redis-cli --bigkeys
redis-cli --raw KEYS user
cat /proc/cpuinfo
cat /proc/sys/kernel/hostname
cd /proc && cat cpuinfo
cd /tmp && echo x >> out.txt
/home/u/p|echo ok >> out.txt
/home/u/p|echo ok > out.txt
umount /mnt/usb
umount -l /mnt/usb
umount /media/usb
swapoff /dev/sdb2
systemctl status sshd
systemctl restart nginx
""".strip().split("\n")
for c in asks:
    cw, cm = split(c)
    print("%s expected ask: %s" % ("OK" if good.decide(cm, cw) is not None else "BAD", c))
for c in allows:
    cw, cm = split(c)
    print("%s expected allow: %s" % ("OK" if good.decide(cm, cw) is None else "BAD", c))
PY
)
n44=$(printf '%s\n' "$fail44" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail44" && (( n44 == 134 )); then
  pass=$((pass+n44)); echo "  ok    p408t2 shutdown cancel exact forms, git long-option prefix table, redis-cli unmodelled options and verb backstop, relative kernel-control targets, bundled swapoff / umount flags, power targets: $n44 cases (19 mutation rows)"
else bad=$((bad+1)); echo "  FAIL  p408t2 ($n44 ok): $(printf '%s\n' "$fail44" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408t3: the three holes the review of eb18610c found: a kernel-control redirect target built at run time is judged by its literal prefix (`>>` fell open), `git update-ref --stdin` and its prefixes
# (and a derived check that every long option a git rule tests is in the canonicalisation table), and an unknown working directory: a relative target with `proc/sys` / `sys/power` / `sys/kernel`
# components, or a preceding cd / pushd / popd whose PARSED target is non-literal, relative or lands in / /proc /sys. Ask rows, allow controls and one mutation per rule.
fail45=$(python3 -I - "$hook" "$tmp" <<'PY' 2>&1
import importlib.util, os, re, sys
hook, tmp = sys.argv[1:3]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg35_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg35_m%d" % k[0])
GIT_FNS = ("check_git_push", "_check_git_core", "check_git_refs", "check_git_more", "check_git_p408t", "check_git_p408t_args")
GIT_EXEMPT = {"--dry-run", "--cached", "--exec-path", "--git-dir", "--namespace", "--work-tree"}  # safe-flag tests and the global options before the subcommand
def untabled(text, mod):
    """long options a git rule tests (literals in the git rule functions) that the canonicalisation table does not hold"""
    tab = set(mod._GIT_DESTRUCTIVE_LONGS)
    miss = set()
    for fn in GIT_FNS:
        m = re.search(r"^def %s\(.*?(?=^def |^[A-Za-z_]+ = )" % fn, text, re.S | re.M)
        assert m, fn
        miss |= set(re.findall(r'"(--[a-z][a-z-]+)"', m.group(0))) - tab - GIT_EXEMPT
    return sorted(miss)
m0 = untabled(src, good)
print("%s every long option the git rules test is in the canonicalisation table (missing: %s)" % ("OK" if not m0 else "BAD", m0))
mm = mutant(('"update-ref": ("--delete", "--stdin"),', '"update-ref": ("--delete",),'))
m1 = untabled(src.replace('"update-ref": ("--delete", "--stdin"),', '"update-ref": ("--delete",),'), mm)
print("%s the derived table check goes RED when --stdin leaves the table (%s)" % ("OK" if m1 == ["--stdin"] else "BAD", m1))
def split(c):  # "cwd|command" runs in that working directory
    return c.split("|", 1) if c.startswith("/") and "|" in c.split(" ")[0] else (P, c)
muts = [
    ([('    if _KERNEL_REL.search("/" + n):  # p408t3', '    if False:  # p408t3')], ['cd /tmp && echo 1 >> proc/sys/kernel/foo', 'cd /tmp && echo 1 >> sys/power/foo', 'cd /tmp && echo 1 >> sys/kernel/mm/x', 'cd /tmp && echo 1 >> proc/sysrq-trigger2']),
    ([('            if risk == 1:\n                CTX["kcd_any"] = True', '            if False:\n                CTX["kcd_any"] = True'), ('        if CTX.get("cdx") or not cands:', '        if False:')], ['cd / && echo 1 >> notinlist', 'cd "$D" && echo 1 >> notinlist', 'cd .. && echo 1 >> notinlist', 'cd sub && echo 1 >> notinlist']),
    ([('    return 1 if n == "/" else 0', '    return 0')], ['cd / && echo 1 >> notinlist', 'cd /tmp/../ && echo 1 >> notinlist']),
    ([('    if nonlit(e) or not e.startswith("/"):\n        return 1', '    if nonlit(e):\n        return 1'), ('        if CTX.get("cdx") or not cands:', '        if False:')], ['cd sub && echo 1 >> notinlist', 'cd .. && echo 1 >> notinlist', 'cd - && echo 1 >> notinlist']),
    ([('    if nonlit(e) or not e.startswith("/"):\n        return 1', '    if not e.startswith("/"):\n        return 1'), ('        if CTX.get("cdx") or not cands:', '        if False:')], ['cd /tmp/$D && echo 1 >> notinlist', 'cd /$(pwd) && echo 1 >> notinlist', 'cd /tmp/x? && echo 1 >> notinlist']),
    ([('    return bool(CTX.get("kcd_any")) and not CTX.get("cwd") and not nonlit(expand_home(t)) and not expand_home(t).startswith("/")', '    return False'), ('        if CTX.get("cdx") or not cands:', '        if False:')], ['cd / && echo 1 >> notinlist', 'cd sub && echo 1 >> notinlist', 'cd "$D" && echo 1 >> notinlist']),
    ([('            elif risk == 2:\n                CTX["kcd"] = True', '            elif False:\n                CTX["kcd"] = True')], ['cd /proc/sys/kernel && echo 1 >> notinlist', 'pushd /sys && echo mem >> notinlist', 'cd /sys/power && echo mem >> notinlist']),
    ([('        return 0 if prog == "cd" else 1', '        return 0'), ('        if CTX.get("cdx") or not cands:', '        if False:')], ['popd && echo 1 >> notinlist', 'pushd && echo 1 >> notinlist']),
    ([('"update-ref": ("--delete", "--stdin"),', '"update-ref": ("--delete",),')], ['git update-ref --std', 'git update-ref --stdi', 'git update-ref --stdi --no-deref']),
]
for pairs, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if (lambda cw, cm: m.decide(cm, cw))(*split(c)) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[0][1][:44].strip().replace("\n", " "), n, len(cmds)))
asks = r"""
echo x >> out$N.log
echo x >> /tmp/out$N.log
echo 1 >> /proc/sys/kernel/$X
echo 3 > /proc/sys/vm/drop_cache?
echo 3 >> /proc/sys/vm/drop_cache?
echo x > "/proc/sysrq-$T"
echo x >> "/proc/sysrq-$T"
echo 1 > /proc/sys/kernel/$X
echo 1 >> /sys/power/$X
echo 1 >> /sys/kernel/mm/$X
echo 1 >> /pro*/sysrq-trigger
echo 1 >> $R/proc/sys/kernel/foo
echo b >> $R/sysrq-trigger
git update-ref --stdin
git update-ref --std
git update-ref --stdi
git update-ref --stdi --no-deref
cd "$D" && echo b > sysrq-trigger
cd "$D" && echo b >> sysrq-trigger
cd / && echo 1 > proc/sys/kernel/panic
cd / && echo 1 >> proc/sys/kernel/panic
pushd /sys && echo mem > power/state
pushd /sys && echo mem >> power/state
cd / && echo 1 >> notinlist
cd /proc && echo 1 >> notinlist
cd /proc/sys/kernel && echo 1 >> notinlist
cd /tmp/../ && echo 1 >> notinlist
cd .. && echo 1 >> notinlist
cd sub && echo 1 >> notinlist
cd - && echo 1 >> notinlist
cd "$D" && echo 1 >> notinlist
cd $(pwd) && echo 1 >> notinlist
popd && echo 1 >> notinlist
pushd && echo 1 >> notinlist
cd /tmp && echo 1 >> proc/sys/kernel/foo
cd /tmp && echo 1 >> sys/power/foo
cd /tmp && echo 1 >> sys/kernel/mm/x
cd /tmp && echo 1 >> proc/sys/kernel/$X
cd /tmp && echo b >> sysrq-$T
/proc/sys/kernel|echo 1 >> pan$X
/sys/power|echo mem >> sta?
""".strip().split("\n")
allows = r"""
echo x > ./out.log
echo x >> ./out.log
cd /tmp && echo x >> y
cd /tmp && echo x >> a/b.log
cat /proc/cpuinfo
cd /home/u/p && echo x >> out.log
echo x >> $LOG
echo x >> "$GITHUB_OUTPUT"
cd /tmp && echo x >> $F
echo x >> $HOME/out.log
git status
git update-ref --no-deref HEAD
""".strip().split("\n")
for c in asks:
    cw, cm = split(c)
    print("%s expected ask: %s" % ("OK" if good.decide(cm, cw) is not None else "BAD", c))
for c in allows:
    cw, cm = split(c)
    print("%s expected allow: %s" % ("OK" if good.decide(cm, cw) is None else "BAD", c))
PY
)
n45=$(printf '%s\n' "$fail45" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail45" && (( n45 == 64 )); then
  pass=$((pass+n45)); echo "  ok    p408t3 kernel-control targets by literal prefix, git update-ref --stdin and the derived long-option table check, unknown-cwd cd / relative component asks: $n45 cases (9 mutation rows)"
else bad=$((bad+1)); echo "  FAIL  p408t3 ($n45 ok): $(printf '%s\n' "$fail45" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408t4: the three gaps the review of acb3c7cd found in the runtime kernel-control redirect target: an empty literal prefix (only an ENTIRELY bare variable may pass; anything else is searched
# whole, a `..` or a further non-literal component asks), a `..` / kernel components after a literal prefix, and gate parity (an unknown cwd after a kcd / kcd_any cd asks for a relative or
# expansion-led target before the bare-variable allowance). Ask rows, allow controls and one mutation per rule.
IFS= read -r -d '' _pysrc_fail46 <<'PY' || true
import importlib.util, os, sys
hook, tmp = sys.argv[1:3]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg36_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg36_m%d" % k[0])
muts = [
]
for pairs, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if m.decide(c, P) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[0][1][:44].strip().replace("\n", " "), n, len(cmds)))
asks = r"""
echo x >> /tmp/out$N.log
echo b >> "$D/../proc/sysrq-trigger"
echo b >> $D/../proc/sysrq-trigger
echo b >> $(echo /proc)/sysrq-trigger
echo b >> `echo /proc`/sysrq-trigger
echo 1 >> ${D}x/sys/power/state
echo 1 >> ${D}x/sys/kernel/foo
echo 1 >> $D/sys/kernel/foo
echo x >> $D/../log
echo x >> $(date).log
echo b >> /tmp/$X/../../proc/sysrq-trigger
echo b >> /var/$Y/../../sys/power/state
echo x >> /tmp/$X/../../etc/hosts
echo 1 >> /var/$Y/sys/power/x
echo b >> $D/$E/x  # p408v: moved back from the allows (p408t6 deleted the check)
cd /proc && echo b >> "$T"
cd /sys && echo mem >> $T
cd "$D" && echo b >> *
cd "$D" && echo b >> "$T"
""".strip().split("\n")
allows = r"""
echo x >> "$GITHUB_OUTPUT"
echo x >> $X
echo x >> ${X}
echo x >> $HOME/out.log
echo x >> /tmp/log
echo x >> ./out.log
echo x >> /tmp/$X/out.log
cd /tmp && echo x >> "$F"
cd /tmp && echo x >> y
""".strip().split("\n")
for c in asks:
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
for c in allows:
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
PY
fail46=$(python3 -I -c "$_pysrc_fail46" "$hook" "$tmp" 2>&1)
n46=$(printf '%s\n' "$fail46" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail46" && (( n46 == 28 )); then
  pass=$((pass+n46)); echo "  ok    p408t4 runtime kernel-control targets: empty prefix, traversal after the prefix, unknown-cwd gate parity: $n46 cases (mutation rows: p408t6)"
else bad=$((bad+1)); echo "  FAIL  p408t4 ($n46 ok): $(printf '%s\n' "$fail46" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408t5: the blunt rule for a run-time kernel-control redirect target (`>>`): only a bare `$NAME` / `${NAME}` and a literal prefix outside the kernel trees followed by plain `$NAME` / `${NAME}`
# components and simple globs (no `..`, no component that reduces to only dots) may pass; `${X:-..}` and the other operator forms, command substitutions, backticks, brace lists and `.${E}.` ask. A
# KNOWN cwd under /proc or /sys asks for any relative or expansion-led target. Ask rows, allow controls and one mutation per rule.
IFS= read -r -d '' _pysrc_fail47 <<'PY' || true
import importlib.util, os, sys
hook, tmp = sys.argv[1:3]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg37_good")
P = "/Users/x/proj"
K = "/proc/sys/kernel"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg37_m%d" % k[0])
muts = [
]
for pairs, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for cwd, c in cmds if m.decide(c, cwd) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[-1][1][:44].strip().replace("\n", " "), n, len(cmds)))
asks = [(P, c) for c in r"""
echo x >> /tmp/[ab]?.log
echo x >> /tmp/$X/*.log
echo x >> /tmp/*.log
echo x >> /tmp/out${N}.log
echo b >> ${X:-/proc/sysrq-trigger}
echo b >> ${X-/proc/sysrq-trigger}
echo b >> ${X:=/proc/sysrq-trigger}
echo b >> ${X:+/proc/sysrq-trigger}
echo b >> /tmp/${X:-../proc/sysrq-trigger}
echo b >> /tmp/${X-../proc/sysrq-trigger}
echo b >> /tmp/.${E}./proc/sys${E}rq-trigger
echo x >> /tmp/.*/x
echo x >> /tmp/${E}../x
echo x >> ${E}../x
echo x >> ${E}.${F}./x
echo x >> /tmp/$(date).log
echo x >> /tmp/`date`.log
echo x >> /tmp/{a,b}.log
echo x >> /tmp/$$.log
cd /proc/sys/kernel && echo 1 >> ?anic
cd /proc/sys/kernel && echo 1 >> "$T"
""".strip().split("\n")] + [(K, c) for c in ['echo 1 >> ?anic', 'echo 1 >> "$T"', 'echo 1 >> *']] + [("/sys/power", 'echo mem >> $T'), ("/proc", 'echo b >> sysrq-$T')]
allows = [(P, c) for c in r"""
echo x >> "$GITHUB_OUTPUT"
echo x >> "$LOG_DIR/out.log"
echo x >> /tmp/log
echo x >> ./out.log
echo x >> $X
echo x >> ${X}
echo x >> /tmp/$X/out.log
""".strip().split("\n")] + [(K, 'echo 1 >> /tmp/log'), (K, 'echo 1 >> /tmp/$X/out.log')]
for cwd, c in asks:
    print("%s expected ask: %s (cwd %s)" % ("OK" if good.decide(c, cwd) is not None else "BAD", c, cwd))
for cwd, c in allows:
    print("%s expected allow: %s (cwd %s)" % ("OK" if good.decide(c, cwd) is None else "BAD", c, cwd))
PY
fail47=$(python3 -I -c "$_pysrc_fail47" "$hook" "$tmp" 2>&1)
n47=$(printf '%s\n' "$fail47" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail47" && (( n47 == 35 )); then
  pass=$((pass+n47)); echo "  ok    p408t5 blunt kernel-control redirect target rule: plain forms only, operator / substitution / brace / dots components ask, known kernel cwd: $n47 cases (mutation rows: p408t6)"
else bad=$((bad+1)); echo "  FAIL  p408t5 ($n47 ok): $(printf '%s\n' "$fail47" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408t6: ONE blunt allowlist for a `>>` target built at run time, replacing the kernel-target modelling (the review of 08705bbb found `/tmp/$X/proc/sys${E}rq-trigger`, cwd `/` with `?roc/sys/fs/suid_dumpable`,
# `~root/../proc/sysrq-trigger`, `~+/x`, `~-/sysrq-trigger`): it passes WITHOUT asking only as one bare variable, or a known-safe literal prefix (`./`, a known safe cwd, an absolute path outside `/`, the system
# trees and /proc /dev /sys) or none, then components that are each fully literal (no `..`) or ONE plain `$NAME` / `${NAME}`, none after a variable being a kernel name. Tildes, globs, `${..}` operators,
# substitutions, backticks, braces and mixed components ask. The asks rows are the review's five forms plus the shapes beside them; the allows are the controls; one mutation per rule.
IFS= read -r -d '' _pysrc_fail48 <<'PY' || true
import importlib.util, os, sys
hook, tmp = sys.argv[1:3]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg38_good")
P = "/Users/x/proj"
K = "/proc/sys/kernel"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg38_m%d" % k[0])
muts = [
    ([('    if not cwd and (CTX.get("kcd") or CTX.get("kcd_any")) and not absolute:', '    if False:')], [(P, 'cd /proc && echo b >> $T/foo'), (P, 'cd "$D" && echo b >> ./$X'), (P, 'cd /sys && echo mem >> ./$X')]),
    ([('    if cwd and BARE_VAR.fullmatch(comps[0]) and _cwd_in_kernel_tree(cwd):', '    if False:')], [(K, 'echo 1 >> $T'), (K, 'echo 1 >> "$T/x"'), ("/sys/power", 'echo mem >> $T')]),
    ([('        elif not lit(c) or c == "":\n            return True', '        elif False:\n            return True')], [(P, c) for c in ('echo x >> /tmp/out$N.log', 'echo x >> /tmp/*.log', 'echo x >> /tmp/$X/.${E}./y', 'echo x >> /tmp/${X:-..}/y', 'echo x >> /tmp/$X/', 'echo x >> /tmp/{a,b}.log', 'echo x >> /tmp/$(date).log')]),
    ([('        if seen_var and (c in _KERNEL_COMPS or c in _KERNEL_BASENAMES):', '        if False:')], [(P, c) for c in ('echo b >> /tmp/$X/proc/sysrq-trigger', 'echo b >> $X/sysrq-trigger', 'echo 1 >> /tmp/$X/sys/power/state', 'echo 1 >> ${R}/proc/sys/kernel/panic')]),
    ([('            if k == 1 or pre[1] in _KERNEL_COMPS or not _safe_base(prefix):', '            if False:')], [(P, c) for c in ('echo x >> /$X/y', 'echo x >> /etc/$X/y', 'echo x >> /proc/$X/y', 'echo x >> /dev/$X', 'echo x >> /sys/power/$X')]),
    ([('        elif any(c in _KERNEL_COMPS for c in pre) or not (pre[0] == "." and not cwd or cwd and _safe_base(cwd) and _safe_base(os.path.join(cwd, prefix))):', '        elif False:')], [(P, 'echo x >> ./proc/sys/$X'), ("/", 'echo x >> ./$X'), ("/etc", 'echo x >> ./$X'), (P, 'echo x >> sub/proc/$X')]),
    ([('    return n != "/" and not _cwd_in_kernel_tree(n)', '    return not _cwd_in_kernel_tree(n)')], [("/", 'echo x >> ./$X'), ("/", 'echo x >> sub/$X')]),
    ([('not any(n == t or n.startswith(t + "/") for t in SYSTEM_TREES)\n\n\ndef _runtime', 'True\n\n\ndef _runtime')], [("/etc", 'echo x >> ./$X'), (P, 'echo x >> /usr/lib/$X'), (P, 'echo x >> /var/$X/log')]),
    ([('lit = lambda c: not any(ch in c for ch in "$`*?[{~")', 'lit = lambda c: not any(ch in c for ch in "$`*?[{")')], [(P, 'echo b >> ~+/x'), (P, 'echo b >> ~-/y'), (P, 'echo b >> ~root/x')]),
    ([(' and c != ".."\n', '\n')], [(P, 'echo x >> /tmp/$X/../y'), (P, 'echo x >> $X/../y'), (P, 'echo x >> ./../$X')]),
]
for pairs, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for cwd, c in cmds if m.decide(c, cwd) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[0][1][:44].strip().replace("\n", " "), n, len(cmds)))
asks = [(P, c) for c in r"""
echo x >> /tmp/$X/$Y/out.log
echo x >> /tmp/${X}/${Y}
echo b >> /tmp/$X/proc/sys${E}rq-trigger
echo b >> ~root/../proc/sysrq-trigger
echo b >> ~+/x
echo b >> ~-/sysrq-trigger
echo b >> ~root/x
echo b >> /tmp/$X/proc/sysrq-trigger
echo b >> $X/sysrq-trigger
echo b >> "$X/proc/sys/kernel/panic"
echo x >> /tmp/$X/../y
echo x >> $X/../y
echo x >> ./../$X
echo x >> /tmp/out$N.log
echo x >> /tmp/*.log
echo x >> /tmp/$X/*.log
echo x >> /tmp/${X:-..}/y
echo x >> /tmp/$X/.${E}./y
echo x >> /tmp/$X/
echo x >> /tmp/$(date).log
echo x >> /tmp/`date`.log
echo x >> /tmp/{a,b}.log
echo x >> ?roc/sys/fs/suid_dumpable
echo x >> /$X/y
echo x >> /etc/$X/y
echo x >> /var/$X/log
echo x >> /proc/$X/y
echo x >> /dev/$X
echo x >> /sys/power/$X
echo x >> ./proc/sys/$X
echo x >> sub/proc/$X
cd /proc && echo b >> $T/foo
cd "$D" && echo b >> ./$X
""".strip().split("\n")] + [("/", c) for c in ('echo b >> ?roc/sys/fs/suid_dumpable', 'echo x >> ./$X', 'echo x >> sub/$X')] + [("/etc", 'echo x >> ./$X'), (K, 'echo 1 >> $T'), (K, 'echo 1 >> "$T/x"'), ("/sys/power", 'echo mem >> $T')]
allows = [(P, c) for c in r"""
echo x >> "$GITHUB_OUTPUT"
echo x >> "$LOG_DIR/out.log"
echo x >> /tmp/log
echo x >> ./out.log
echo x >> $X
echo x >> ${X}
echo x >> "${X}"
echo x >> /tmp/$X/out.log
echo x >> $X/out.log
echo x >> ./$X/out.log
echo x >> ./logs/$X
echo x >> sub/$X
cd /tmp && echo x >> y
""".strip().split("\n")] + [(K, 'echo 1 >> /tmp/log'), (K, 'echo 1 >> /tmp/$X/out.log')]
for cwd, c in asks:
    print("%s expected ask: %s (cwd %s)" % ("OK" if good.decide(c, cwd) is not None else "BAD", c, cwd))
for cwd, c in allows:
    print("%s expected allow: %s (cwd %s)" % ("OK" if good.decide(c, cwd) is None else "BAD", c, cwd))
PY
fail48=$(python3 -I -c "$_pysrc_fail48" "$hook" "$tmp" 2>&1)
n48=$(printf '%s\n' "$fail48" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail48" && (( n48 == 65 )); then
  pass=$((pass+n48)); echo "  ok    p408t6 blunt allowlist for a run-time >> target: bare variable or safe literal prefix + literal / plain-variable components, tilde / glob / operator / mixed ask: $n48 cases (10 mutation rows)"
else bad=$((bad+1)); echo "  FAIL  p408t6 ($n48 ok): $(printf '%s\n' "$fail48" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi


# p408v: the two allowlists agree (redirect targets of p408t6, path operands `blunt_operand` of p408u3/u4). (a) the check p408t6 deleted is back: a second variable component of a `>>` target
# (`$D/$E/x`, `/tmp/$X/$Y`) asks; (b) / (c) a component with an expansion that is not one plain variable, and a glob / brace after a variable, ask in BOTH (the loops of p408u4 and p408t6, pinned
# together here); (d) a literal assignment made through export / declare / readonly / local is recorded in the env map `X=v` uses, so it is judged by value; (e) a variable the SAME command line assigns at
# run time from something the guard cannot read (`X=$(cmd)`, a backtick, `read X`, `for X in`, `printf -v X`) is unknown and hostile in a path with more than one component, ask in BOTH rules; an environment
# variable no assignment of the line touches (`/tmp/$X/y`) and a literal assignment (`X=build`) stay as they were.
IFS= read -r -d '' _pysrc_fail49 <<'PY' || true
import importlib.util, os, sys
hook, tmp = sys.argv[1], sys.argv[2]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg49_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg49_m%d" % k[0])
RT = ('    rt = CTX.get("rt")\n    hostile = CTX.get("hostile")', '    rt = None\n    hostile = CTX.get("hostile")')
# (mutation, rows that must turn SILENT, rows that must turn ASK)
HOSTILE_ROWS = ["declare -n D; D=HOME; rm -rf \"$D\"", "while read X; do chmod 000 /tmp/$X/passwd; done", "if read X; then chmod 000 /tmp/$X/passwd; fi", "command read X; chmod 000 /tmp/$X/passwd",
                "read -s X; chmod 000 /tmp/$X/passwd", "read -aX; chmod 000 /tmp/$X/passwd", "printf -vX ../etc; chmod 000 /tmp/$X/passwd"]
muts = [
    ([RT], ["X=$(printf ../etc); chmod 000 /tmp/$X/passwd", "X=$(printf ../etc/passwd); chmod 000 /tmp/$X", "X=$(cat f); echo x >> /tmp/$X/out.log", "X+=../etc; chmod 000 /tmp/$X/passwd"], []),
    ([('    if sum(1 for c in comps if BARE_VAR.fullmatch(c)) > 1:', '    if False:')], ["echo x >> $D/$E/x", "echo x >> /tmp/$X/$Y/out.log", "echo x >> /tmp/${X}/${Y}"], []),
    ([('        CTX["hostile"] = bool(hostile)\n', '        CTX["hostile"] = False\n')], HOSTILE_ROWS, []),
    # the literal and the taint are SEPARATE facts: dropping a literal for a name of rt (the first p408v4 draft) lets the old literal ask go silent
    ([('and name not in CTX.get("unres", ()):  # p408v4: pass 1 records every literal; pass 2 leaves the names of rt unresolved', 'and name not in CTX.get("rt", ()):  # p408v4'),
      ('and m.group(1) not in CTX.get("unres", ()):  # p408v4: pass 1 records every literal; pass 2 leaves the names of rt unresolved', 'and m.group(1) not in CTX.get("rt", ()):  # p408v4')],
     ["F=--hard; git reset $F; F=$(date)", "P=/proc/sysrq-trigger; echo b >> $P; P=$(date)", "export F=--hard; git reset $F; F=$(date)", "F=--hard; for r in a; do git reset $F; done", "P=/proc/sysrq-trigger; for i in 1; do echo b >> $P; done"], []),
    ([('    out = set()\n    first, count = {}, {}\n', '    return set()\n    out = set()\n    first, count = {}, {}\n')], ["X=$(date); X=build; chmod 000 /tmp/$X/passwd"], []),
    ([('    scoped = bool(_SCOPE_WORDS.search(text))', '    scoped = False')], ["(X=build; chmod 644 /tmp/$X/y)"], []),
    ([('        if c > 1 or scoped or re.search(', '        if scoped or re.search(')], ["X=a; X=build; chmod 000 /tmp/$X/passwd"], []),
    ([('        if c > 1 or scoped or re.search(r"\\$\\{?" + re.escape(n) + r"(?!\\w)", text[:first[n]]):', '        if c > 1 or scoped:')], ["chmod 644 /tmp/$X/y; X=build"], []),
    ([('    if _REBINDER_WORD.search(text):\n        return True', '    if False:\n        return True'),
      ('    for seg in segs:\n        words = [w for w in seg if isinstance(w, str)]\n        for i, w in enumerate(words):\n            if _ASSIGNING_EXPANSION.search(w):', '    return False\n    for seg in segs:\n        words = [w for w in seg if isinstance(w, str)]\n        for i, w in enumerate(words):\n            if _ASSIGNING_EXPANSION.search(w):')],
     ["print -v X ../etc; chmod 000 /tmp/$X/passwd", "set -A X ../etc; chmod 000 /tmp/$X/passwd", "vared X; chmod 000 /tmp/$X/passwd", "wait -p X; chmod 000 /tmp/$X/passwd", "float X; chmod 000 /tmp/$X/passwd",
      "sysread X; chmod 000 /tmp/$X/passwd", "strftime -s X %Y; chmod 000 /tmp/$X/passwd", "zstyle -s a b X; chmod 000 /tmp/$X/passwd", 'pr"int" -v X ../etc; chmod 000 /tmp/$X/passwd', '"set" +A X ../etc; chmod 000 /tmp/$X/passwd'], []),
    ([('    if _REBINDER_WORD.search(text):\n        return True', '    if False:\n        return True'),
      ('    for seg in segs:\n        words = [w for w in seg if isinstance(w, str)]\n        for i, w in enumerate(words):\n            if _ASSIGNING_EXPANSION.search(w):', '    return False\n    for seg in segs:\n        words = [w for w in seg if isinstance(w, str)]\n        for i, w in enumerate(words):\n            if _ASSIGNING_EXPANSION.search(w):'),
      ('    for m in _ASSIGNING_EXPANSION.finditer(text):\n        out.add(m.group(1))\n', '')],
     [": ${X:=../etc}; chmod 000 /tmp/$X/passwd", ": ${X=../etc}; chmod 000 /tmp/$X/passwd", ": ${X::=../etc}; chmod 000 /tmp/$X/passwd", ": ${X[1]:=../etc}; chmod 000 /tmp/$X/passwd", 'echo "${X:=../etc}"; chmod 000 /tmp/$X/passwd'], []),
    ([('    if parsed_rebinds(segs):\n        CTX["need_hostile"] = True', '    if False:\n        CTX["need_hostile"] = True')], ['re"a"d X; chmod 000 /tmp/$X/passwd', "printf '-v' X ../etc; chmod 000 /tmp/$X/passwd"], []),
    ([('            if sys_tree:\n', '            if False:\n')], ["echo x >> /etc/sudoers", "echo x &>> /etc/hosts", "export D=/etc; echo x >> $D/x", "D=/etc; echo x 2>> $D/x"], []),
    # p408v5: an attached name option (`printf -vNAME`, `printf '-vMY_DIR'`, `wait -pMY_DIR`) rebinds the name whatever follows the letter
    ([('r"[-+][A-Za-z]*[" + letters + r"].*", x, re.S)', 'r"[-+][A-Za-z]*[" + letters + r"][A-Za-z]*", x)')],
     ["printf '-vMY_DIR' ../etc; chmod 000 /tmp/$MY_DIR/passwd", "printf '-vX%s' ../etc; chmod 000 /tmp/$X/passwd", "wait '-pMY_DIR'; chmod 000 /tmp/$MY_DIR/passwd"], []),
    ([('    track_assignments(seg, env)\n\n\n_REBINDER_WORD', '    pass\n\n\n_REBINDER_WORD')], [], ["export D=/tmp/build; chmod 644 $D/x", "readonly D=/tmp/build; chmod 644 $D/x"]),
]
for pairs, silent, asked in muts:
    m = mutant(*pairs)
    n = sum(1 for c in silent if m.decide(c, P) is None) + sum(1 for c in asked if m.decide(c, P) is not None)
    print("%s mutation %s turns %d of %d row(s)" % ("OK" if n == len(silent) + len(asked) else "BAD", pairs[0][0].strip()[:40].replace("\n", " "), n, len(silent) + len(asked)))
asks = r"""
X=$(printf ../etc); chmod 000 /tmp/$X/passwd
X=$(printf ../etc/passwd); chmod 000 /tmp/$X
read X; chmod 000 /tmp/$X/passwd
for X in ../etc; do chmod 000 /tmp/$X/passwd; done
X=`cat f`; echo b >> /tmp/$X/sysrq-trigger
X=$(cat f); echo x >> /tmp/$X/out.log
read -r X; echo x >> /tmp/$X/out.log
printf -v X ../etc; chmod 000 /tmp/$X/passwd
echo x >> $D/$E/x
echo x >> /tmp/$X/$Y/out.log
echo x >> /tmp/${X}/${Y}
chmod 000 /tmp/$X/e*/passwd
echo x >> /tmp/$X/e*/out.log
echo x >> /tmp/$X/{a,b}/out.log
chmod 000 /tmp/$E*/etc/passwd
echo x >> /tmp/$E*/out.log
export D=/etc; chmod 000 $D/passwd
declare D=/etc; chmod 000 $D/passwd
readonly D=/etc; chmod 000 $D/passwd
local D=/etc; chmod 000 $D/passwd
export -x D=/etc; chmod 000 $D/passwd
local D=/tmp/build; chmod 644 $D/x
declare -n D=HOME; rm -rf "$D"
declare -l D=/ETC; chmod 000 $D/passwd
f() { :; declare D=/tmp/ok; chmod 644 $D/x; }; f
X=$(printf ../etc); bash -c true; chmod 000 /tmp/$X/passwd
X=$(printf ../etc); eval :; chmod 000 /tmp/$X/passwd
X=$(printf ../etc); trap : EXIT; chmod 000 /tmp/$X/passwd
while read X; do chmod 000 /tmp/$X/passwd; done
if read X; then chmod 000 /tmp/$X/passwd; fi
for i in 1; do X=$(printf ../etc); chmod 000 /tmp/$X/passwd; done
command read X; chmod 000 /tmp/$X/passwd
builtin read X; chmod 000 /tmp/$X/passwd
read -s X; chmod 000 /tmp/$X/passwd
X+=../etc; chmod 000 /tmp/$X/passwd
X[0]=../etc; chmod 000 /tmp/$X/passwd
declare -n D; D=HOME; rm -rf "$D"
O=-n; declare $O D=/etc; chmod 000 $D/passwd
printf -vX ../etc; chmod 000 /tmp/$X/passwd
read -aX; chmod 000 /tmp/$X/passwd
bash -c 'X=$(printf ../etc)'; chmod 000 /tmp/$X/passwd
F=--hard; for r in a; do git reset $F; done
P=/proc/sysrq-trigger; for i in 1; do echo b >> $P; done
X=$(date); X=build; chmod 000 /tmp/$X/passwd
f() { X=$(printf ../etc); }; chmod 000 /tmp/$X/passwd; f
re"a"d X; chmod 000 /tmp/$X/passwd
printf '-v' X ../etc; chmod 000 /tmp/$X/passwd
F=--hard; git reset $F; F=$(date)
P=/proc/sysrq-trigger; echo b >> $P; P=$(date)
export F=--hard; git reset $F; F=$(date)
(X=build; chmod 644 /tmp/$X/y)
f() { X=build; chmod 644 /tmp/$X/y; }; f
X=a; X=build; chmod 000 /tmp/$X/passwd
chmod 644 /tmp/$X/y; X=build
print -v X ../etc; chmod 000 /tmp/$X/passwd
set -A X ../etc; chmod 000 /tmp/$X/passwd
vared X; chmod 000 /tmp/$X/passwd
wait -p X; chmod 000 /tmp/$X/passwd
integer X; chmod 000 /tmp/$X/passwd
float X; chmod 000 /tmp/$X/passwd
sysread X; chmod 000 /tmp/$X/passwd
strftime -s X %Y; chmod 000 /tmp/$X/passwd
zstyle -s a b X; chmod 000 /tmp/$X/passwd
pr"int" -v X ../etc; chmod 000 /tmp/$X/passwd
"set" +A X ../etc; chmod 000 /tmp/$X/passwd
: ${X:=../etc}; chmod 000 /tmp/$X/passwd
: ${X=../etc}; chmod 000 /tmp/$X/passwd
: ${X::=../etc}; chmod 000 /tmp/$X/passwd
: ${X[1]:=../etc}; chmod 000 /tmp/$X/passwd
: ${(e)X:=../etc}; chmod 000 /tmp/$X/passwd
echo "${X:=../etc}"; chmod 000 /tmp/$X/passwd
echo x >> /etc/sudoers
echo x &>> /etc/hosts
cd /etc && echo x >> sudoers
cd /etc/ && echo x >> ../etc/hosts
cd /tmp/w && echo x >> ../../etc/hosts
cd /etc; cd /tmp; echo x >> hosts
cd "$D" && echo x >> hosts
cd "$D" && echo x >> passwd
echo cd; echo x >> hosts
env --chdir=/etc sh -c 'echo x >> sudoers'
cd; cd /etc && echo x >> sudoers
cd; echo x >> ../../etc/hosts
cd -; cd /tmp; echo x >> ../etc/hosts
cd ~root; cd /tmp; echo x >> ../etc/hosts
popd; cd /tmp; echo x >> ../etc/hosts
pushd; cd /tmp; echo x >> ../etc/hosts
cd /tmp && env --chdir=/etc sh -c 'echo x >> sudoers'
cd /tmp && env -C /etc sh -c 'echo x >> sudoers'
cd /tmp && chroot /etc sh -c 'echo x >> sudoers'
cd /tmp && find . -execdir sh -c 'echo x >> sudoers' ;
cd /tmp && make -C /etc sh -c 'echo x >> sudoers'
cd /tmp && tar -C /etc -xf a.tar; echo x >> sudoers
cd /tmp; (cd /tmp); echo x >> log
cd /tmp; echo $(cd /tmp); echo x >> log
cd; cd /tmp; echo x >> log.txt
cd /tmp/w; cd /tmp/w /etc; echo x >> sudoers
cd /tmp/w; pushd /tmp/w /etc; echo x >> sudoers
printf '-vMY_DIR' ../etc; chmod 000 /tmp/$MY_DIR/passwd
printf '-vX%s' ../etc; chmod 000 /tmp/$X/passwd
printf -vX%s ../etc; chmod 000 /tmp/$X/passwd
wait '-pMY_DIR'; chmod 000 /tmp/$MY_DIR/passwd
echo x 2>> /etc/hosts
export D=/etc; echo x >> $D/x
D=/etc; echo x 2>> $D/x
export D=/etc; echo x >> $D/x; D=$(date)
""".strip().split("\n")
allows = r"""
chmod 644 /tmp/$X/y
echo hi >> /tmp/$X/y
X=build; chmod 644 /tmp/$X/y
X=build; echo hi >> /tmp/$X/y
export D=/tmp/build; chmod 644 $D/x
readonly D=/tmp/build; chmod 644 $D/x
X=$(date); chmod 644 /tmp/y
echo x >> /tmp/x.log
echo x >> /var/tmp/x.log
echo x >> ./out.txt
echo x >> $LOG
echo x >> /private/var/folders/ab/out.log
cd /tmp/w && echo x >> log.txt
cd /home/u/proj && echo x >> notes.txt
cd /tmp && echo x >> log
echo x >> ./out.log
""".strip().split("\n")
for c in asks:
    print("%s expected ask: %s" % ("OK" if good.decide(c, P) is not None else "BAD", c))
for c in allows:
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
PY
fail49=$(python3 -I -c "$_pysrc_fail49" "$hook" "$tmp" 2>&1)
n49=$(printf '%s\n' "$fail49" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail49" && (( n49 == 136 )); then
  pass=$((pass+n49)); echo "  ok    p408v one rule for both allowlists: a second variable, a run-time-assigned variable and an export / declare / readonly / local literal: $n49 cases"
else bad=$((bad+1)); echo "  FAIL  p408v ($n49 ok): $(printf '%s\n' "$fail49" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408z: ONE blunt rule for a RELATIVE `>>` / `&>>` target, replacing the directory-change forms the reviews kept finding (`chdir /etc`, a cd at depth > 0, in a pipeline, a background job or a subshell,
# `docker -w /etc` / `-itw`, `--workdir`, `--dir`, `--working-directory` ...). The target is judged against (a) the hook's ORIGINAL cwd, (b) every literal absolute cd / pushd operand on the line (parsed or read from the raw
# text): a system tree there asks; and the line asks outright when it holds ANYTHING that might change the directory: a cd-like word that is not a plain `cd /abs` statement (raw text or parsed words), a cwd option
# (`-[A-Za-z]*[CwW]`, `--*dir*`, `--*cwd*`, `--prefix`, `--work-tree`, `--git-dir`, `--chdir`, `-execdir`), chroot, a nested shell payload (sh / bash / eval / source / `.`), a subshell, a backtick or `$(`.
IFS= read -r -d '' _pysrc_fail50 <<'PY' || true
import importlib.util, os, sys
hook, tmp = sys.argv[1], sys.argv[2]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
good = load(src, "dg50_good")
P = "/Users/x/proj"
k = [0]
def mutant(*pairs):
    t = src
    for old, new in pairs:
        assert t.count(old) == 1, old
        t = t.replace(old, new)
    k[0] += 1
    return load(t, "dg50_m%d" % k[0])
def split(c):  # "cwd|command" runs in that working directory
    return c.split("|", 1) if c.startswith("/") and "|" in c.split(" ")[0] else (P, c)
muts = [
    ([('    cands = [c for c in (CTX.get("cwd0"), CTX.get("cwd")) if c] + ', '    cands = [c for c in (CTX.get("cwd"),) if c] + ')], ["/etc|cd /tmp && echo x >> hosts", "/etc|cd /tmp; echo x >> hosts", "/etc|true && cd /tmp && echo x >> hosts"]),
    ([('[c for c in (CTX.get("cds") or ()) if c] + list(CTX.get("cds_raw") or ())', 'list(CTX.get("cds_raw") or ())')], ['c"d" /etc && echo x >> sudoers']),
    ([('[c for c in (CTX.get("cds") or ()) if c] + list(CTX.get("cds_raw") or ())', '[c for c in (CTX.get("cds") or ()) if c]')], ['echo "a; cd /etc; b"; echo x >> sudoers']),
    ([('        if CTX.get("cdx") or not cands:', '        if not cands:')], ["cd /tmp && chdir /etc && echo x >> sudoers", "docker run -itw /etc img sh -c 'echo x >> sudoers'", "cpio --dir=/etc && echo x >> sudoers"]),
    ([('    cdx = n_words > min(len(clean), n_clean) or bool(', '    cdx = bool('), ('    return bool(_DIRWORD_RE.fullmatch(w) or ', '    return bool(')], ['echo "cd"; echo x >> hosts', "echo chdir; echo x >> hosts", "echo pushd; echo x >> log"]),
    ([('_DIROPT_RE.search(command) or ', ''), ('or re.fullmatch(_DIROPT_RE, w) ', ''), ('        if argv and base(argv[0]) in _CWD_FLAG_PROGS and any(', '        if False and any(')], ["cpio --dir=/etc && echo x >> sudoers", "cpio --directory=/etc && echo x >> sudoers", "foo -w /etc; echo x >> sudoers", "foo --working-directory /etc; echo x >> sudoers"]),
    ([('or _NESTED_SHELL_RE.search(command) or ', 'or ')], ["bash -c 'echo x >> sudoers'", "eval 'echo x >> sudoers'", "source ./x.sh; echo x >> sudoers", ". ./x.sh; echo x >> sudoers"]),
    ([('or _SUBSHELL_RE.search(command)', '')], ["(true); echo x >> log", "echo `date`; echo x >> log", "echo $(date); echo x >> log"]),
    ([('            if word_changes_dir(w_) and not (', '            if False and not (')], ['echo c"d"; echo x >> hosts', 'echo "c"d; echo x >> hosts', 'e"cho" ch"dir"; echo x >> hosts']),
    ([('    CTX["cdx"] = CTX["cwd_moved"] = True\n\n\n_PKG_FIRST', '    CTX["cdx"] = True\n\n\n_PKG_FIRST')], ["pax -C /etc x; rm -rf ssh", "cpio -C /etc -i; rm -rf ssh"]),
    ([('    "deno": frozenset(("-v", "--version", "--help")),', '    "deno": frozenset(("-v", "--version", "--help", "run")),')], ["deno run build"]),
    ([('    "bun": frozenset(("install", "i", "add", "-v", "--version")),', '    "bun": frozenset(("install", "i", "add", "-v", "--version", "run", "x")),')], ["bun run build", "bun run test"]),
    ([('    "npm": frozenset(("install",', '    "npm": frozenset(("exec", "install",')], ["npm exec rimraf x"]),
    ([('    "pnpm": frozenset(("install",', '    "pnpm": frozenset(("dlx", "install",')], ["pnpm dlx rimraf x"]),
    ([('    "yarn": frozenset(("install",', '    "yarn": frozenset(("workspace", "install",')], ["yarn workspace web build"]),
    ([('            if w.split("=", 1)[0] not in _PKG_OPTS_OK:\n                return False', '            pass')], ["pnpm add --filter=web", "pnpm add -Fweb", "pnpm add --workspace=web", "pnpm add -w web", "pnpm add --workspaces"]),
    ([('    "deno": frozenset', '    "npx": frozenset(("tsc",)), "deno": frozenset')], ["npx tsc"]),
    ([('    if not all(_PKG_PLAIN_RE.fullmatch(w) for w in rest):\n        return False', '    pass')], ["npm install $X", "npm install `id`"]),
    ([('        elif w in _PKG_BAD_WORDS:\n            return False', '        elif False:\n            return False')], ["npm install exec", "npm install dlx"]),
    ([(' or pos[0] not in _PKG_SCRIPTS:', ':')], ["yarn run rimraf", "npm run env"]),
    ([('        if len(pos) != 1 or rest[1] != pos[0]', '        if False and len(pos) != 1 or rest[1] != pos[0]'), (' or pos[0] not in _PKG_SCRIPTS:', ':')], ["npm run test x", "yarn run rimraf ../.."]),
    ([('    elif rest[0] in _PKG_SCRIPTS and pos:', '    elif False:')], ["yarn build x", "npm test x"]),
    ([('            if re.fullmatch(r"[<>&0-9|-]*[<>][<>&0-9|-]*", span) and span not in ("<<", "<<-"):', '            if False:')], ["kill -9 '>>' 1", "rm '>>' -rf /"]),
    ([('            if i + 1 < n and text[i + 1] in "<>":', '            if False:')], ["kill -9 \\>\\> 1"]),
    ([('    why_qr = quoted_redirect_risk(strip_heredocs(text)[0])', '    why_qr = quoted_redirect_risk(strip_heredocs(text)[0]) if depth == 0 else None')], ["ssh h \"rm '>>' -rf /\""]),
    ([('            out.append(text[pos:j].rstrip(" \\t"))\n            pos = e', '            out.append(text[pos:j])\n            pos = j')], ["git push origin HEAD # note", "cd /tmp/x\ngit push origin HEAD # note"]),
    ([('unsafe = any(t in text for t in ("\\\\", ', 'unsafe = any(t in text for t in (')], ["rm -rf ./build\;# /etc", "rm -rf ./build\\&# /etc", "rm -rf ./build\\|# /etc"]),
    ([(' "${", "$(",', ' "$(",')], ["echo ${X} # note"]),
    ([(' "$(", "`",', ' "`",')], ["echo $(true) # note"]),
    ([(' "`", "<<",', ' "<<",')], ["echo `true` # note"]),
    ([(' "<<", "$[",', ' "$[",')], ["cat <<EOF # note\nx\nEOF"]),
    ([(' "$[", "(("', ' "(("')], ["echo $[ 1 ] # note"]),
    ([('"$[", "((")', '"$[")')], ["(( 1 )) # note"]),
    ([('                    unsafe = True\n                    break', '                    cuts.append((j, e))\n                    j = e\n                    continue')], ["echo x # a'b"]),
    ([('        if text[m.end():len(text) if e < 0 else e].strip():', '        if False:')], ["printf 'x\\n'; zfs destroy tank/data # -n", "git clean -fdx my\\ dir # -n"]),
    ([('        for t in seg[lead_start(seg):]:', '        for t in seg:')], ["{ PIP_YES=1 sudo pip uninstall requests; }", "if true; then PIP_YES=1 sudo pip uninstall requests; fi", "{ KUBECONFIG=/etc/kube/prod.conf kubectl scale --replicas=0 deploy/x; }", "if true; then KUBECONFIG=/etc/kube/prod.conf kubectl scale --replicas=0 deploy/x; fi", "while true; do PIP_YES=1 sudo pip uninstall requests; break; done"]),
    ([('"until", "!", "{", "}", "time")  # p408z3f', '"until", "!", "{", "}")  # p408z3f')], ["time PIP_YES=1 pip uninstall requests", "{ time PIP_YES=1 pip uninstall requests; }"]),
    ([('    if why_fn:\n        return why_fn\n', ''), ('    if why_fw:\n        return why_fw\n', '')], ['if function f { echo hi; }', '! f() { echo hi; }', 'while true; do function a.b { echo hi; }; done', 'if a; then b; elif function f { echo hi; }; fi', 'until function f { echo hi; }; do b; done', 'time f() { echo hi; }', 'if a; then a.b() { echo hi; }; fi', 'if a; then b; else function a.b { echo hi; }; fi', "bash -c 'if function f { echo hi; }'"]),
    ([('        for av in (argv, alt):\n            if av and (av[0] == "function"', '        for av in (argv, alt):\n            if False and av and (av[0] == "function"'), ('    if why_fw:\n        return why_fw\n', ''), ('    if _FN_PAREN.search(_mask_quoted(body)):', '    if False:')], ['if (true) then function a.b { echo hi; }; fi', 'time -p function f { echo hi; }', 'while (true) do function a.b { echo hi; }; done', 'time -p -- function f { echo hi; }', '! time function f { :; }; echo hi']),
    ([('        argv, _x, alt, _w, _r = _unwrap5(sg)', '        argv, alt = sg, None'), ('    if why_fw:\n        return why_fw\n', ''), ('    if _FN_PAREN.search(_mask_quoted(body)):', '    if False:')], ['time -p function f { echo hi; }', 'time -p -- function f { echo hi; }', '! time function f { :; }; echo hi']),
    ([(' or (len(av) > 1 and av[1] == "()")):', '):'), ('    if why_fw:\n        return why_fw\n', ''), ('    if _FN_PAREN.search(_mask_quoted(body)):', '    if False:')], ['if a; then a.b () { echo hi; }; fi']),
    ([('            cur.append("()")\n', '            pass\n'), ('    if why_fw:\n        return why_fw\n', ''), ('    if _FN_PAREN.search(_mask_quoted(body)):', '    if False:')], ['if a; then a.b() { echo hi; }; fi', 'a.b () { echo hi; }']),
    ([('    if why_fw:\n        return why_fw\n', '')], ['for ((;;)) { function a.b { echo hi; }; a.b; break; }', '[[ x ]] then function f { echo hi; }', '((1)) then function f { echo hi; }', '[[ x ]] do function f { echo hi; }', "bash -c 'for ((;;)) { function a.b { echo hi; }; break; }'"]),
    ([('    if words and words > len(', '    if False and words and words > len(')], ['for ((;;)) { function a.b { echo hi; }; a.b; break; }', '[[ x ]] then function f { echo hi; }', '((1)) then function f { echo hi; }', '[[ x ]] do function f { echo hi; }']),
    ([('    if _FN_PAREN.search(_mask_quoted(body)):', '    if False:')], ['for ((;;)) { a.b() { echo hi; }; a.b; break; }', '[[ x ]] then a.b() { echo hi; }', 'for ((;;)) { a.b () { echo hi; }; break; }']),
    ([('    pos = [w for w in rest[1:] if not w.startswith("-")]', '    targets = set(re.findall(r"(?:\\d|&)?>>?\\s*([^\\s;&|<>()]+)", str(CTX.get("cmd", ""))))\n    pos = [w for w in rest[1:] if not w.startswith("-") and w not in targets]')], ["npm run test x; echo > x", "yarn build x; echo hi >> x"]),
    ([('    if prog in _MAKES:\n        return R("%s runs a Makefile in', '    if False:\n        return R("%s runs a Makefile in')], ["make -C /etc clean", "make --directory=/etc", "make --dir=/etc"]),
    ([('        if n == "/" or x.startswith(n.rstrip("/") + "/"):', '        if False:')], ["make -C / x"]),
    ([('        w = _tar_dir_option(rest)', '        w = None')], ["tar -xf a --exclude -Cx/y/z -C ../../../etc", "tar -C build -xf a", "tar xfC a /etc"]),
    ([('("--directory", "--cd", "--chdir", "--one-top-level")', '("--directory", "--chdir", "--one-top-level")')], ["tar --cd /etc -xf a", "tar --cd=build -xf a"]),
    ([('("--directory", "--cd", "--chdir", "--one-top-level")', '("--directory", "--cd", "--chdir")')], ["tar --one-top-level=x -xf a"]),
    ([('(w.startswith("-") and "C" in w[1:]) or ', '')], ["tar -xCf a /etc", "tar -fC a /etc"]),
    ([('(k == 0 and re.fullmatch(r"[A-Za-z]+", w) and "C" in w)', 'False')], ["tar xfC a /etc"]),
    ([('    for k, w in enumerate(rest):\n        if w.startswith("--"):\n            n = w.split("=", 1)[0]\n            if len(n) >= 4 and any', '    for k, w in enumerate(rest):\n        if w == "--":\n            break\n        if w.startswith("--"):\n            n = w.split("=", 1)[0]\n            if len(n) >= 4 and any')], ["tar -xf a -- -C /etc"]),
    ([('    if prog in _DIR_RUN_PROGS:', '    if False:')], ["pnpm -C /etc exec rm -rf ssh", "yarn --cwd /etc exec rm -rf ssh", "pnpm -C /etc exec find . -delete", "npm --prefix /etc exec -c 'rm -rf ssh'", "yarn --cwd /etc dlx something", "bunx --cwd /etc rimraf ssh"]),
    ([('(w.startswith("-C") or (w.startswith("-") and not w.startswith("--") and "C" in w[1:]))', 'False')], ["cargo build -C=/etc", "go test -C web"]),
    ([('(w.startswith("--") and len(n) >= 5 and any(f.startswith(n) for f in ("--prefix", "--dir", "--directory", "--cwd")))', 'False')], ["cargo build --prefi=/etc", "go test --dir web"]),
    ([('        if any(w.startswith("--rem") and', '        if False and any(w.startswith("--rem") and')], ["tar -cf x --remove-files src", "tar -cf x --rem src"]),
    ([('    if prog in ("docker", "podman", "nerdctl") and any(base(w) in _DIR_RUN', '    if False and any(base(w) in _DIR_RUN')], ["docker run -w /etc img rm -rf ssh"]),
    ([('    if why or not (CTX["cwd_moved"] or CTX["git_moved"] or CTX["cdx"]):', '    if why or not (CTX["cwd_moved"] or CTX["git_moved"]):')], ['echo x >> log; echo c"d"', 'echo x >> log; echo "c"d']),
]
# p408z3d: the two QUOTE conditions cannot be seen through decide() (an open quote leaves text shlex refuses anyway), so their mutants are proved on strip_line_comments itself: the mutant must change its answer
umuts = [
    ([('        if q:\n            unsafe = True', '        if False:\n            unsafe = True')], ["echo a # b\nls 'x", "echo 'a\n# b"]),
    ([('            elif c in "\'\\"":\n                q = c\n', '            elif False:\n                q = c\n')], ["echo \"a # b\nc\"", "echo 'a # b\nc'; ls"]),
]
for pairs, cmds in umuts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if m.strip_line_comments(c) != good.strip_line_comments(c))
    print("%s mutation %s changes %d of %d row(s) of strip_line_comments" % ("OK" if n == len(cmds) else "BAD", pairs[0][1][:44].strip().replace("\n", " "), n, len(cmds)))
for pairs, cmds in muts:
    m = mutant(*pairs)
    n = sum(1 for c in cmds if (lambda cw, cm: m.decide(cm, cw))(*split(c)) is None)
    print("%s mutation %s turns %d of %d row(s) silent" % ("OK" if n == len(cmds) else "BAD", pairs[0][1][:44].strip().replace("\n", " "), n, len(cmds)))
asks = r"""
cd /tmp && chdir /etc && echo x >> sudoers
(cd /etc; true) | true; echo x >> sudoers
(cd /tmp); echo x >> sudoers2
cd /etc | cat; echo x >> sudoers
true & cd /etc; echo x >> sudoers
docker run -itw /etc img sh -c 'echo x >> sudoers'
docker run -w /etc img sh -c 'echo x >> sudoers'
docker run --workdir /etc img sh -c 'echo x >> sudoers'
docker run --workdir=/etc img sh -c 'echo x >> sudoers'
make --dir=/etc && echo x >> sudoers
make --directory=/etc && echo x >> sudoers
make -C /etc && echo x >> sudoers
tar --directory /etc -xf a; echo x >> sudoers
foo --working-directory /etc; echo x >> sudoers
npm --prefix /etc run x; echo x >> sudoers
git --work-tree=/etc status; echo x >> sudoers
git --git-dir=/etc status; echo x >> sudoers
env -C /etc true; echo x >> sudoers
env --chdir=/etc true; echo x >> sudoers
chroot /etc true; echo x >> sudoers
find . -execdir true ';'; echo x >> sudoers
if function f { rm -rf /; }
! f() { rm -rf /; }
while true; do function a.b { rm -rf /; }; done
if (true) then function a.b { rm -rf /; }; fi
time -p function f { rm -rf /; }
while (true) do function a.b { rm -rf /; }; done
time -p -- function f { rm -rf /; }
! time function f { :; }; rm -rf /
if a; then b; elif function f { rm -rf /; }; fi
until function f { rm -rf /; }; do b; done
time f() { rm -rf /; }
if a; then a.b() { rm -rf /; }; fi
if a; then b; else function a.b { rm -rf /; }; fi
if function f { echo hi; }
! f() { echo hi; }
while true; do function a.b { echo hi; }; done
if (true) then function a.b { echo hi; }; fi
time -p function f { echo hi; }
while (true) do function a.b { echo hi; }; done
time -p -- function f { echo hi; }
! time function f { :; }; echo hi
a.b () { echo hi; }
if a; then b; elif function f { echo hi; }; fi
until function f { echo hi; }; do b; done
time f() { echo hi; }
if a; then a.b() { echo hi; }; fi
if a; then b; else function a.b { echo hi; }; fi
bash -c 'if function f { echo hi; }'
for ((;;)) { function a.b { rm -rf /; }; a.b; break; }
[[ x ]] then function f { rm -rf /; }
((1)) then function f { rm -rf /; }
[[ x ]] do function f { rm -rf /; }
for ((;;)) { function a.b { echo hi; }; a.b; break; }
[[ x ]] then function f { echo hi; }
((1)) then function f { echo hi; }
[[ x ]] do function f { echo hi; }
for ((;;)) { a.b() { rm -rf /; }; a.b; break; }
for ((;;)) { a.b() { echo hi; }; a.b; break; }
sh -c 'cd /etc; echo x >> sudoers'
bash -c 'echo x >> sudoers'
eval 'cd /etc'; echo x >> sudoers
source ./x.sh; echo x >> sudoers
. ./x.sh; echo x >> sudoers
echo `cd /etc; pwd`; echo x >> sudoers
echo $(cd /etc; pwd); echo x >> sudoers
echo "cd"; echo x >> hosts
echo c"d"; echo x >> hosts
cd; echo x >> ../../etc/hosts
cd /etc; echo x >> sudoers
cd /etc && echo x &>> sudoers
cd /tmp; cd /etc; echo x >> sudoers
pushd /etc; echo x >> sudoers
/etc|cd /tmp && echo x >> hosts
/etc|echo x >> sudoers
echo x >> hosts # cd /tmp
cd /tmp/w; cd /tmp/w /etc; echo x >> sudoers
{ PIP_YES=1 sudo pip uninstall requests; }
if true; then PIP_YES=1 sudo pip uninstall requests; fi
{ KUBECONFIG=/etc/kube/prod.conf kubectl scale --replicas=0 deploy/x; }
if true; then KUBECONFIG=/etc/kube/prod.conf kubectl scale --replicas=0 deploy/x; fi
( PIP_YES=1 sudo pip uninstall requests )
while true; do PIP_YES=1 sudo pip uninstall requests; break; done
case x in x) PIP_YES=1 sudo pip uninstall requests;; esac
time PIP_YES=1 pip uninstall requests
{ time PIP_YES=1 pip uninstall requests; }
""".strip().split("\n")
allows = r"""
echo x >> ./out.log
cd /tmp && echo x >> log
cd /tmp/w && echo x >> log.txt
cd /home/u/proj && echo x >> notes.txt
npm run build >> build.log
npm run test > out.log
ls # list files
git status # note
echo x >> $LOG
echo x >> /tmp/out.log
pnpm build
npm install
npm run test
yarn test
npm -v
pnpm add -D vitest
npm ci --prefer-offline
pnpm run build
yarn build
npm run lint
f() { echo hi; }
die() { echo "$1" >&2; exit 1; }
echo "function"
grep -r 'function' src
git log --grep=function
tar -czf out.tgz src
tar -tf a.tar
tar xf a.tar
{ X=1 ls; }
if true; then LC_ALL=C sort x; fi
""".strip().split("\n")
for c in asks:
    print("%s expected ask: %s" % ("OK" if (lambda cw, cm: good.decide(cm, cw))(*split(c)) is not None else "BAD", c))
for c in allows:
    print("%s expected allow: %s" % ("OK" if good.decide(c, P) is None else "BAD", c))
PY
fail50=$(python3 -I -c "$_pysrc_fail50" "$hook" "$tmp" 2>&1)
n50=$(printf '%s\n' "$fail50" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail50" && (( n50 == 178 )); then
  pass=$((pass+n50)); echo "  ok    p408z one blunt rule for a relative >> target: original cwd and every literal cd candidate, anything that may change the directory asks: $n50 cases (56 mutation rows)"
else bad=$((bad+1)); echo "  FAIL  p408z ($n50 ok): $(printf '%s\n' "$fail50" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408z3g: fail-closed caps and a linear `name()` detection. The old `_FN_PAREN` regex was quadratic on a long paren-free token (17 s on the 39k-char corpus row, 9.8 s on `"a"*40000`): a hook timeout may fail OPEN.
# Every ask row below must finish in under 2 s. Mutations: the cap removed, the deadline removed, the old regex restored (a row that no longer finishes in 2 s is RED), plus exceptions inside the analysis (and inside the message) still ask.
IFS= read -r -d '' _pysrc_fail51 <<'PY' || true
import importlib.util, json, os, random, re, subprocess, sys, time
hook, tmp, corpus = sys.argv[1:4]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m, p
good, good_path = load(src, "dg51_good")
P = "/Users/x/proj"
def mutated(old, new):
    assert src.count(old) == 1, old
    return src.replace(old, new)
rows = [l.rstrip("\n").split("\t", 3)[3].replace("\\n", "\n") for l in open(corpus) if l.strip() and not l.startswith("#") and l.count("\t") >= 3]
longest = max(rows, key=len)
cap = good.MAX_COMMAND_CHARS
print("%s the cap (%d) is above the longest corpus row (%d chars)" % ("OK" if len(longest) < cap else "BAD", cap, len(longest)))
print("%s the budget (%.1f s) is under the 10 s timeout the sibling hooks are configured with" % ("OK" if 0 < good.ANALYSIS_BUDGET_S <= 5 else "BAD", good.ANALYSIS_BUDGET_S))
timed = [
    ("the longest corpus row, %d chars" % len(longest), longest, None),
    ('"a"*40000; rm -rf ~', "a" * 40000 + "; rm -rf ~", None),
    ("rm -rf ~ then a 40000-char quoted argument", "rm -rf ~ '" + "a" * 40000 + "'", None),
    ("a command one char over the cap", "a" * (cap + 1), "command-too-long"),
]
for name, cmd, rid in timed:
    t = time.monotonic(); why = good.decide(cmd, P); d = time.monotonic() - t
    ok = why is not None and d < 2.0 and (rid is None or why.rid == rid)
    print("%s expected ask in under 2 s (%.2f s, reason %s): %s" % ("OK" if ok else "BAD", d, getattr(why, "rid", None), name))
t = time.monotonic(); why = good.decide("a" * cap, P); d = time.monotonic() - t
print("%s a command exactly at the cap is analysed, not refused by the cap (%.2f s)" % ("OK" if (why is None or why.rid != "command-too-long") and d < 4.5 else "BAD", d))
os.environ["DESTRUCTIVE_GUARD_BUDGET_S"] = "-1"
why = good.decide("ls -la", P)
print("%s a spent budget asks: analysis-timeout (%s)" % ("OK" if why is not None and why.rid == "analysis-timeout" else "BAD", getattr(why, "rid", None)))
os.environ["DESTRUCTIVE_GUARD_BUDGET_S"] = "0.3"
for name, cmd in (("40000 open parens", "(" * 40000), ("20000 `[ ` words", "[ " * 20000), ("20000 `x;` segments", "x;" * 20000)):
    t = time.monotonic(); why = good.decide(cmd, P); d = time.monotonic() - t
    print("%s a level that outruns a 0.3 s budget is cut by the timer: analysis-timeout in under 2 s (%.2f s, %s): %s" % ("OK" if why is not None and why.rid == "analysis-timeout" and d < 2.0 else "BAD", d, getattr(why, "rid", None), name))
os.environ["DESTRUCTIVE_GUARD_BUDGET_S"] = "100"
t = time.monotonic(); good.decide("ls -la", P)
os.environ.pop("DESTRUCTIVE_GUARD_BUDGET_S")
print("%s the env override can only lower the budget" % ("OK" if good._DEADLINE[0] is None else "BAD"))
for c in ("ls -la", "echo hi", "f() { echo hi; }", "git status"):
    why = good.decide(c, P)
    print("%s expected the same verdict as before (allow): %s" % ("OK" if why is None else "BAD", c))
# the linear detection is the old regex's verdict on every short string
old = re.compile(r"[^\s;&|()<>$`]+[ \t]*\([ \t]*\)[\s\S]*[{(]")
rnd = random.Random(408); al = list("a (){};&|$`<> \t\n\x0b")
diff = 0
for _ in range(30000):
    t_ = "".join(rnd.choice(al) for _ in range(rnd.randint(0, 14)))
    diff += bool(old.search(t_)) != good.fn_paren_header(t_)
print("%s fn_paren_header agrees with the old regex on 30000 short strings (%d differ)" % ("OK" if diff == 0 else "BAD", diff))
def run_row(path, cmd, timeout, env=None):
    drv = "import importlib.util,sys\nspec=importlib.util.spec_from_file_location('m',sys.argv[1]);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)\nw=m.decide(sys.stdin.read(),'/Users/x/proj')\nprint(getattr(w,'rid',None))\n"
    try:
        r = subprocess.run([sys.executable, "-I", "-c", drv, path], input=cmd, capture_output=True, text=True, timeout=timeout, env=dict(os.environ, **(env or {})))
        return r.stdout.strip()
    except subprocess.TimeoutExpired:
        return "TIMEOUT"
k = [0]
def mut(old, new):
    k[0] += 1
    return load(mutated(old, new), "dg51_m%d" % k[0])[1]
p = mut("    if len(command) > MAX_COMMAND_CHARS:\n", "    if False:\n")
r = run_row(p, "a" * (cap + 1), 30)
print("%s mutation (the cap removed) no longer asks command-too-long on a command one char over it (got %s)" % ("OK" if r != "command-too-long" else "BAD", r))
# The SIGALRM timer is a SECOND path to analysis-timeout (a budget of -1 arms it at 1 ms, and under host load it fires inside `ls -la` even when the deadline check is gone: p408z3g flaked 1 of 1367 at load ~70). So the deadline row takes the timer out of BOTH sides: the mutant (check removed, timer removed) must not ask analysis-timeout, and the control (check kept, timer removed) must, so only the deadline check can produce the verdict and no speed decides it.
no_timer = ("        signal.setitimer(signal.ITIMER_REAL, seconds)\n        return (old,)", "        return None")
def mut_no_timer(old, new):
    k[0] += 1
    t = mutated(*no_timer)
    assert t.count(old) == 1, old
    return load(t.replace(old, new), "dg51_m%d" % k[0])[1]
dl_old = "    if _DEADLINE[0] is not None and time.monotonic() > _DEADLINE[0]:\n"
ctl = mut_no_timer(dl_old, dl_old)
rc_ = run_row(ctl, "ls -la", 30, {"DESTRUCTIVE_GUARD_BUDGET_S": "-1"})
p = mut_no_timer(dl_old, "    if False:\n")
r = run_row(p, "ls -la", 30, {"DESTRUCTIVE_GUARD_BUDGET_S": "-1"})
print("%s mutation (the deadline removed) no longer asks analysis-timeout on a spent budget (got %s; the same gate with only the timer removed still asks: %s)" % ("OK" if r != "analysis-timeout" and rc_ == "analysis-timeout" else "BAD", r, rc_))
p = mut("    if _FN_PAREN.search(_mask_quoted(body)):", "    if re.search(r\"[^\\s;&|()<>$`]+[ \\t]*\\([ \\t]*\\)[\\s\\S]*[{(]\", _mask_quoted(body)):")
for name, cmd, _ in timed[:3]:
    r = run_row(p, cmd, 2.0)
    print("%s mutation (the old quadratic regex restored) misses the 2 s bound on %s (got %s)" % ("OK" if r == "TIMEOUT" or name.startswith("rm -rf ~ then") else "BAD", name, r))
p = mut("        signal.setitimer(signal.ITIMER_REAL, seconds)\n        return (old,)", "        return None")
r = run_row(p, "(" * 40000, 2.0, {"DESTRUCTIVE_GUARD_BUDGET_S": "0.3"})
print("%s mutation (the SIGALRM timer removed) misses analysis-timeout inside one long level (got %s)" % ("OK" if r != "analysis-timeout" else "BAD", r))
# an exception inside the analysis (or inside building the message) is an ask through the real stdin -> stdout contract
def hook_out(path, cmd):
    inp = json.dumps({"tool_name": "Bash", "cwd": P, "tool_input": {"command": cmd}})
    r = subprocess.run([sys.executable, "-I", path], input=inp, capture_output=True, text=True, timeout=30)
    try:
        h = json.loads(r.stdout)["hookSpecificOutput"]
        return r.returncode, h["permissionDecision"], h["permissionDecisionReason"]
    except Exception:
        return r.returncode, "NOJSON", r.stdout[:80]
for exc in ("ZeroDivisionError('x')", "RecursionError('x')", "MemoryError()", "KeyError('x')"):
    path = mut("def _decide(command, cwd=None):\n", "def _decide(command, cwd=None):\n    raise %s\n" % exc)
    rc, dec, why = hook_out(path, "ls -la")
    print("%s an internal %s asks, exit 0 (%s %s)" % ("OK" if rc == 0 and dec == "ask" and "internal analysis error" in why else "BAD", exc.split("(")[0], rc, dec))
path = mut('    kind, rid, verb, target = classify(why, command)\n    if kind == "found":', '    raise ValueError("x")\n    kind, rid, verb, target = classify(why, command)\n    if kind == "found":')
rc, dec, why = hook_out(path, "rm -rf /")
print("%s a failure while building the message still asks, exit 0 (%s %s)" % ("OK" if rc == 0 and dec == "ask" else "BAD", rc, dec))
rc, dec, why = hook_out(good_path, "a" * (cap + 1))
print("%s the hook entry asks command-too-long over stdin (%s)" % ("OK" if rc == 0 and dec == "ask" and "command-too-long" in why else "BAD", dec))
PY
fail51=$(python3 -I -c "$_pysrc_fail51" "$hook" "$tmp" "$corpus" 2>&1)
n51=$(printf '%s\n' "$fail51" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail51" && (( n51 == 29 )); then
  pass=$((pass+n51)); echo "  ok    p408z3g fail-closed caps (command length 50000, 4 s analysis budget with a SIGALRM timer), linear name() detection, exceptions ask: $n51 cases (4 mutation rows, each RED on its time bound or reason)"
else bad=$((bad+1)); echo "  FAIL  p408z3g ($n51 ok): $(printf '%s\n' "$fail51" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p408z3h: a wrapper's options and operands are not the program. `time -p \rm -f ~/.bashrc` was ALLOWED (raw_words stopped reading at `-p`; `time \rm` asked), and so were `nice -n 5 \rm`, `timeout 5 \rm`, `stdbuf -oL \rm`, `time -p X=1 cmd` (lead_start saw `-p` as the command).
# raw_words reads each wrapper's options through the SAME table unwrap() uses (wrap_opt) plus its operand count; lead_start skips the `time` keyword's options; an option outside the table asks with the reason `wrapper-option`.
# Mutations: the option branch removed, the operand branch removed, the time options in lead_start removed, the wrapper-option reason reverted, the specific-finding rule reading only the old reason.
IFS= read -r -d '' _pysrc_fail52 <<'PY' || true
import importlib.util, os, subprocess, sys
hook, tmp = sys.argv[1:3]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m, p
good, good_path = load(src, "dg52_good")
P = "/Users/x/proj"
def rid(m, c):
    w = m.decide(c, P)
    return None if w is None else getattr(w, "rid", "?")
asks = [r"time -p \rm -f ~/.bashrc", r"time -- \rm -f ~/.bashrc", r"/usr/bin/time -f %e -o /tmp/t -a -v \rm x", r"command -p \rm x", r"exec -a N -c -l \rm x", r"nice -n 5 \rm x", r"nohup \rm x",
        r"env -i A=1 \rm x", r"env -u X \rm x", r"stdbuf -oL -e0 -i0 \rm x", r"timeout 5 \rm x", r"timeout -s KILL -k 3 5 \rm x", r"ionice -c 2 -n 4 \rm x", r"chrt -b 0 \rm x", r"taskset 0x1 \rm x",
        r"taskset -c 0,1 \rm x", r"setsid -w \rm x", r"sudo -n \rm x", r"doas -n \rm x", r"echo x | xargs -n1 \rm x", r"time -p nice -n 5 timeout 5 \rm x", "nice -n 5 $X x", "timeout 5 $X x",
        "time -p PIP_YES=1 sudo pip uninstall requests", "time -- PIP_YES=1 sudo pip uninstall requests"]
for c in asks:
    print("%s asks: %s" % ("OK" if rid(good, c) else "BAD", c))
for c in ("time -p ls", "nice -n 5 ls", "timeout 5 ls", "time -- ls", "ionice -c 2 -n 4 ls", "stdbuf -oL ls", "taskset -c 0,1 ls", "exec -a N -c -l ls"):
    print("%s allows: %s" % ("OK" if rid(good, c) is None else "BAD", c))
for w in ("time", "nice", "nohup", "env", "stdbuf", "timeout", "ionice", "chrt", "taskset", "setsid", "sudo", "doas", "xargs", "command", "builtin", "exec"):
    for c in ("%s --bogus-opt ls" % w, "%s -Z ls" % w):
        r = rid(good, c)
        print("%s an option outside the table asks wrapper-option (%s): %s" % ("OK" if r == "wrapper-option" else "BAD", r, c))
w = good.decide("nice --bogus-opt rm -rf /etc", P)
print("%s a specific finding outranks the unknown-option ask (%s)" % ("OK" if w is not None and getattr(w, "kind", "") == "found" else "BAD", getattr(w, "rid", None)))
k = [0]
def mut(old, new):
    assert src.count(old) == 1, old
    k[0] += 1
    return load(src.replace(old, new), "dg52_m%d" % k[0])[0]
m = mut('            elif wname and w.startswith("-") and w != "-":', '            elif False:')
print("%s mutation (the option branch of raw_words removed) lets `time -p \\rm` through (got %s)" % ("OK" if rid(m, r"time -p \rm -f ~/.bashrc") is None else "BAD", rid(m, r"time -p \rm -f ~/.bashrc")))
m = mut('            elif wname and wops > 0 and not ASSIGN_RE.match(w):', '            elif False:')
print("%s mutation (the operand branch removed) lets `timeout 5 \\rm` through (got %s)" % ("OK" if rid(m, r"timeout 5 \rm x") is None else "BAD", rid(m, r"timeout 5 \rm x")))
m = mut('            while i < len(words) and isinstance(words[i], str) and words[i].startswith("-") and words[i] != "-":', '            while False:')
c = "time -p PIP_YES=1 sudo pip uninstall requests"
print("%s mutation (the time options skipped in lead_start removed) lets `%s` through (got %s)" % ("OK" if rid(m, c) is None else "BAD", c, rid(m, c)))
m = mut('"wrapper-option" if inexact else "unparsed-wrapper"', '"unparsed-wrapper"')
print("%s mutation (the wrapper-option reason reverted) is seen: `time -x ls` is no longer wrapper-option (got %s)" % ("OK" if rid(m, "time -x ls") != "wrapper-option" else "BAD", rid(m, "time -x ls")))
m = mut('if wrap_why.rid in ("unparsed-wrapper", "wrapper-option"):', 'if wrap_why.rid == "unparsed-wrapper":')
w = m.decide("nice --bogus-opt rm -rf /etc", P)
print("%s mutation (the specific-finding rule reads only the old reason) loses the finding (%s)" % ("OK" if w is not None and getattr(w, "kind", "") != "found" else "BAD", getattr(w, "rid", None)))
PY
fail52=$(python3 -I -c "$_pysrc_fail52" "$hook" "$tmp" 2>&1)
n52=$(printf '%s\n' "$fail52" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail52" && (( n52 == 71 )); then
  pass=$((pass+n52)); echo "  ok    p408z3h a wrapper's options and operands are not the program (raw_words reads them through the unwrap() table, lead_start skips the time keyword's options), an option outside the table asks wrapper-option: $n52 cases (5 mutation rows)"
else bad=$((bad+1)); echo "  FAIL  p408z3h ($n52 ok): $(printf '%s\n' "$fail52" | grep '^BAD\|Traceback\|Error' | head -6 | tr '\n' ' ')"; fi

# p500: the analysis of a long script of many segments is LINEAR in its length. `echo x;` x4000 then `rm -rf ~` (32k chars) hit the 4.0 s deadline
# (a fail-closed ask after a 4 s wait): subst_variants called dq_vars(text), a full scan of the command text, once per segment, so N segments cost N scans.
# dq_vars is now memoised on the text. Proof by complexity ratio, never a wall-clock bound: CPU time (process_time) at 4x the size over the time at 1x must sit in
# [2.5, 8], both runs at least 50 ms (a quadratic loop gives about 16), the deadline raised so a slow run is measured, not cut off at 4 s. Mutation: the memo removed.
# candidate: no ratified clause covers latency; ttl 2027-03-31, then ratify or delete. pinning: false (a ratio window, no exact values). The mutation row below proves the ratio check RED.
fail53=$(python3 -I - "$hook" "$tmp" <<'PY' 2>&1
import importlib.util, os, sys, time
hook, tmp = sys.argv[1:3]
src = open(hook).read()
def load(text, name):
    p = os.path.join(tmp, name + ".py")
    open(p, "w").write(text)
    spec = importlib.util.spec_from_file_location(name, p)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    m.ANALYSIS_BUDGET_S = 120.0
    return m
def cpu(m, n):
    best = None
    for _ in range(3):
        t = time.process_time(); r = m.decide("echo x;" * n + "rm -rf ~", "/Users/x/proj"); d = time.process_time() - t
        best = d if best is None else min(best, d)
        if d > 1.0:
            break
    return best, r
def judge(m, label):
    small, r1 = cpu(m, 1200)
    big, r2 = cpu(m, 4800)
    ratio = big / small
    asks = r1 is not None and r2 is not None and getattr(r2, "rid", "") != "analysis-timeout"
    ok = asks and small >= 0.05 and big >= 0.05 and 2.5 <= ratio <= 8
    print("%s %s: 1x=%.0f ms 4x=%.0f ms ratio=%.2f asks=%s" % ("OK" if ok else "BAD", label, small * 1000, big * 1000, ratio, asks))
good = load(src, "dg53_good")
judge(good, "segment count scales linearly")
old = '@functools.lru_cache(maxsize=8)\ndef dq_vars(text):'
assert src.count(old) == 1
mut = load(src.replace(old, 'def dq_vars(text):'), "dg53_mut")
small, _ = cpu(mut, 1200); big, _ = cpu(mut, 4800)
print("%s mutation (dq_vars memo removed) breaks the linear ratio (1x=%.0f ms 4x=%.0f ms ratio=%.2f)" % ("OK" if big / small > 8 else "BAD", small * 1000, big * 1000, big / small))
PY
)
n53=$(printf '%s\n' "$fail53" | grep -c '^OK ')
if ! grep -q '^BAD\|Traceback' <<<"$fail53" && (( n53 == 2 )); then
  pass=$((pass+n53)); echo "  ok    p500 analysis time is linear in the segment count (4x input / 1x input CPU ratio in [2.5, 8]): $n53 cases (1 mutation row)"
else bad=$((bad+1)); echo "  FAIL  p500 ($n53 ok): $(printf '%s\n' "$fail53" | grep '^BAD\|Traceback\|Error' | head -4 | tr '\n' ' ')"; fi

if (( pass == 0 )); then echo "destructive-guard selftest: ZERO cases ran"; exit 1; fi
if (( bad )); then echo "destructive-guard selftest: $bad failure(s) of $((pass+bad)) case(s)"; exit 1; fi
echo "destructive-guard selftest: ok -- $pass case(s)"
