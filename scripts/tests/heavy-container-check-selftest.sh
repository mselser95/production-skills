#!/usr/bin/env bash
# heavy-container-check-selftest.sh -- scripts/heavy-container-check.py on scratch fixture trees. A compliant heavy suite is green;
#   per rule one fixture breaks it: missing --cpus, missing --user, root --user, missing --rm, a heavy Make target not routed through
#   the serialising wrapper, run-suite.sh that ignores it. Also: a suite NOT classified heavy by the registry is not judged; the
#   heavy class comes from suite-inputs.tsv (tool:docker) and from prepush-host-needs.tsv; a docker run reached through a script the
#   suite calls is judged; a docker run inside a quoted string or a comment is not; no wrapper in the repo = wrapper rule off.
#   MUTATIONS: per rule a copy of the checker with that rule disabled passes the fixture that breaks it (RED because of the rule).
#   RATCHET (p592): a violation in the baseline is green; a NEW one is RED; a baseline entry that no longer occurs is RED (STALE);
#   --update-baseline drops stale entries and REFUSES while there is a new finding (baseline untouched); keys carry no line number.
#   STRINGS: a docker run on a line inside a multi-line quoted string or a heredoc body is content, not a command.
# One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the rule is LAND.md prose, fixtures are synthetic.
# shellcheck disable=SC2016  # fixture text is single-quoted on purpose
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
chk="$root/scripts/heavy-container-check.py"
T="$(mktemp -d "${TMPDIR:-/tmp}/heavyctr.XXXXXX")"; trap 'rm -rf "$T"' EXIT
ok=0; bad=0
check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; ok=$((ok + 1)); else echo "FAIL $1 (want '$2', got '$3')"; bad=$((bad + 1)); fi; }
GOOD='docker run --rm --init --cpus 2 --user 1000:1000 --pids-limit 2048 --network none img true'

mk() { # fresh compliant fixture root $T/r: heavy suite a-selftest.sh (tool:docker), light suite b-selftest.sh
  rm -rf "$T/r"; mkdir -p "$T/r/s" "$T/r/benchmarks" "$T/r/scripts"
  printf '#!/usr/bin/env bash\n%s\n' "$GOOD" > "$T/r/s/a-selftest.sh"
  printf '#!/usr/bin/env bash\necho hi\n' > "$T/r/s/b-selftest.sh"
  printf '%s\t%s\t%s\n%s\t%s\n' s/a-selftest.sh . tool:docker s/b-selftest.sh . > "$T/r/benchmarks/suite-inputs.tsv"
  : > "$T/r/benchmarks/prepush-host-needs.tsv"
  printf 'suite:\n\t@bash scripts/run-suite.sh $(S)\n' > "$T/r/Makefile"
  printf '#!/usr/bin/env bash\nbash "$1"\n' > "$T/r/scripts/run-suite.sh"
}
sut() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$T/r/$2"; }
run() { python3 -I -B "${SCRIPT:-$chk}" --root "$T/r"; }
rc() { run >/dev/null 2>&1; echo $?; }
n() { run 2>/dev/null | grep -c "^FAIL $1 "; }

mk; check "compliant heavy suite: exit 0" 0 "$(rc)"
check "compliant heavy suite: no FAIL line" 0 "$(run | grep -c '^FAIL')"
check "summary says no wrapper -> rule not enforced" 1 "$(run | grep -c 'wrapper rule not enforced')"

mk; sut 'docker run --rm --user 1000 img true' s/a-selftest.sh
check "missing --cpus: flags FAIL" 1 "$(n flags)"; check "missing --cpus: exit 1" 1 "$(rc)"
mk; sut 'docker run --rm --cpus 2 img true' s/a-selftest.sh
check "missing --user: flags FAIL" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 --user 0:0 img true' s/a-selftest.sh
check "root --user 0:0: flags FAIL" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 -u root img true' s/a-selftest.sh
check "root -u root: flags FAIL" 1 "$(n flags)"
mk; sut 'docker run --cpus 2 --user 1000 img true' s/a-selftest.sh
check "missing --rm: flags FAIL" 1 "$(n flags)"
mk; sut 'docker run -d --cpus 2 --user 1000 img true' s/a-selftest.sh
check "-d without --rm: flags FAIL" 1 "$(n flags)"
mk; sut 'podman run --rm img true' s/a-selftest.sh
check "podman run judged too" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus=2 --user="$(id -u):$(id -g)" img true' s/a-selftest.sh
check "--cpus=2 and a variable --user accepted" 0 "$(n flags)"
mk; sut 'timeout 60 docker run --rm \
  --cpus 2 \
  --user 1000:1000 img true' s/a-selftest.sh
check "backslash continuation joined" 0 "$(n flags)"

mk; sut 'docker run img true' s/b-selftest.sh
check "non-heavy suite is not judged" 0 "$(n flags)"
mk; sut 'bash helper.sh' s/b-selftest.sh; sut 'docker run img true' s/helper.sh
check "docker run in a script a NON-heavy suite calls: not judged" 0 "$(n flags)"
mk; sut 'bash s/helper.sh' s/a-selftest.sh; sut 'docker run img true' s/helper.sh
check "docker run in a script the heavy suite calls: judged" 1 "$(n flags)"
mk; printf 's/b-selftest.sh\tdocker\n' >> "$T/r/benchmarks/prepush-host-needs.tsv"; sut 'docker run img true' s/b-selftest.sh
check "heavy via prepush-host-needs.tsv" 1 "$(n flags)"
mk; sut '# docker run img true
echo "docker run img true"
echo "$(docker run --rm --cpus 2 --user 1 img true)"' s/a-selftest.sh
check "comment and quoted string not judged; \$( inside quotes is" 0 "$(n flags)"

mk; printf 'heavy:\n\tdocker run img true\n' >> "$T/r/Makefile"
check "Make target with a bare docker run: flags FAIL" 1 "$(n flags)"
mk; printf 'x:\n\t@bash s/b-selftest.sh\n' >> "$T/r/Makefile"
check "Make target running only a light suite: not judged" 0 "$(n flags)"

# wrapper rule: the repo has scripts/heavy.sh
mk; printf '#!/usr/bin/env bash\nexec "$@"\n' > "$T/r/scripts/heavy.sh"
check "wrapper present, run-suite.sh ignores it: wrapper FAIL" 1 "$(n wrapper)"
printf '#!/usr/bin/env bash\nbash scripts/heavy.sh bash "$1"\n' > "$T/r/scripts/run-suite.sh"
printf 'suite:\n\t@bash scripts/heavy.sh bash s/a-selftest.sh\nhb:\n\t@bash s/a-selftest.sh\n' > "$T/r/Makefile"
check "wrapper present: routed target ok, unrouted heavy target FAILs" 1 "$(n wrapper)"
printf 'suite:\n\t@bash scripts/heavy.sh bash s/a-selftest.sh\n' > "$T/r/Makefile"
check "wrapper present, everything routed: green" 0 "$(rc)"

# strings: lines inside a multi-line "..." / '...' string and a heredoc body are content (a 3-line string defeated the old
# one-line-lookback); the same command after the string closes is judged again
mk; sut 'echo "usage:
  bash x
  docker run img true
  more"
echo done' s/a-selftest.sh
check "docker run on the 3rd line of a multi-line string: not judged" 0 "$(n flags)"
mk; sut "echo 'usage:
  bash x
  docker run img true'
echo done" s/a-selftest.sh
check "docker run inside a multi-line single-quoted string: not judged" 0 "$(n flags)"
mk; sut 'cat <<'"'"'EOF'"'"'
docker run img true
EOF
echo done' s/a-selftest.sh
check "docker run in a heredoc body: not judged" 0 "$(n flags)"
mk; sut 'echo "usage:
  docker run img true"
docker run img true' s/a-selftest.sh
check "docker run after the string closes: judged (and only that one)" 1 "$(n flags)"
mk; sut 'grep -q x <<<"$y"
docker run img true' s/a-selftest.sh
check "a here-string is not a heredoc: the next line is judged" 1 "$(n flags)"

# fail-closed parser (p595): each case is a bypass the first string/heredoc skip let through, now caught
mk; sut 'echo "usage:
  more text" ; docker run img true' s/a-selftest.sh
check "closing-quote line then docker run (no flags): judged" 1 "$(n flags)"
mk; sut "echo 'usage:
  more text'; docker run --privileged img true" s/a-selftest.sh
check "single-quote closing line then docker run --privileged: judged" 1 "$(n flags)"
mk; sut 'echo "<<EOF"; docker run img true
echo done' s/a-selftest.sh
check "fake << inside double quotes does not open a heredoc: docker run judged" 1 "$(n flags)"
mk; sut "echo '<<EOF'; docker run img true
echo done" s/a-selftest.sh
check "fake << inside single quotes: docker run judged" 1 "$(n flags)"
mk; sut 'true # <<EOF
docker run img true' s/a-selftest.sh
check "<< in a comment does not open a heredoc: docker run judged" 1 "$(n flags)"
mk; sut 'x=$((1<<2)); docker run img true
echo done' s/a-selftest.sh
check "<< in arithmetic does not open a heredoc: docker run judged" 1 "$(n flags)"
mk; sut 'echo "ran: $(docker run img true)"' s/a-selftest.sh
check "\$(docker run) inside a double-quoted string: judged" 1 "$(n flags)"
mk; sut 'echo "usage:
  now $(docker run img true)
  end"' s/a-selftest.sh
check "\$(docker run) on the 2nd line of a multi-line string: judged" 1 "$(n flags)"
mk; sut 'echo "a `docker run img true` b"' s/a-selftest.sh
check "backtick docker run inside a double-quoted string: judged" 1 "$(n flags)"
mk; sut "echo \$'it\\'s'; docker run img true
echo done" s/a-selftest.sh
check "\$'...' ANSI-C string with an escaped quote: docker run after it judged" 1 "$(n flags)"
mk; sut 'echo "never closed
docker run img true' s/a-selftest.sh
check "unterminated double quote: a parse FAIL (never silent)" 1 "$(n parse)"
check "unterminated double quote: exit 1" 1 "$(rc)"
mk; sut 'cat <<EOF
docker run img true' s/a-selftest.sh
check "heredoc still open at EOF: a parse FAIL" 1 "$(n parse)"
mk; sut 'cat <<EOF | bash
docker run img true
EOF' s/a-selftest.sh
check "heredoc piped to bash with docker run: judged as code" 1 "$(n flags)"
mk; sut "ssh host <<'EOF'
docker run img true
EOF" s/a-selftest.sh
check "quoted heredoc fed to ssh: judged as code" 1 "$(n flags)"
mk; sut 'bash <<EOF
docker run --rm --cpus 2 --user 1000 img true
EOF' s/a-selftest.sh
check "heredoc to bash with a compliant docker run: green" 0 "$(rc)"
mk; sut 'cat <<EOF
x $(docker run img true)
EOF' s/a-selftest.sh
check "\$(docker run) in an UNQUOTED heredoc body: judged" 1 "$(n flags)"
mk; sut "cat <<'EOF'
x \$(docker run img true)
EOF" s/a-selftest.sh
check "\$(docker run) in a QUOTED heredoc body: not judged" 0 "$(n flags)"
mk; sut 'echo "tab:
  a" \
  ; docker run img true' s/a-selftest.sh
check "continuation after a closing quote: judged" 1 "$(n flags)"
mk; sut "echo 'a \\
docker run img true'" s/a-selftest.sh
check "backslash-newline inside single quotes is not a continuation: not judged" 0 "$(n flags)"

# ratchet: the baseline lists today's findings by stable key; new = RED, stale = RED, --update-baseline only removes
bl="$T/r/scripts/heavy-container-baseline.tsv"
seed() { python3 -I -B "$chk" --root "$T/r" --keys > "$T/keys.txt" 2>/dev/null; cp "$T/keys.txt" "$bl"; }
upd() { python3 -I -B "${SCRIPT:-$chk}" --root "$T/r" --update-baseline; }
V1='docker run --rm --cpus 2 img true'
V2='docker run --rm --cpus 2 img other'
mk; sut "$V1" s/a-selftest.sh; seed
check "baseline holds the violation: exit 0" 0 "$(rc)"
check "baseline holds the violation: no FAIL line" 0 "$(run | grep -c '^FAIL')"
check "baseline key has no line number" 0 "$(grep -cE ':[0-9]+' "$bl")"
sut "

$V1" s/a-selftest.sh
check "same violation moved to another line: still baselined" 0 "$(rc)"
sut "$V1
$V2" s/a-selftest.sh
check "NEW violation beside a baselined one: exit 1" 1 "$(rc)"; check "NEW violation: one FAIL line" 1 "$(run | grep -c '^FAIL')"
sut 'true' s/a-selftest.sh
check "violation fixed but left in the baseline (stale): exit 1" 1 "$(rc)"; check "stale: one STALE line" 1 "$(run | grep -c '^STALE')"
check "stale: no FAIL line" 0 "$(run | grep -c '^FAIL')"

mk; sut "$V1" s/a-selftest.sh; seed; sut 'true' s/a-selftest.sh
upd >/dev/null 2>&1; check "update-baseline drops the stale entry: exit 0" 0 "$?"
check "update-baseline: baseline now empty" 0 "$(grep -vc '^#' "$bl")"; check "after the update the check is green" 0 "$(rc)"
mk; sut "$V1" s/a-selftest.sh; seed; before="$(shasum "$bl")"
sut "$V1
$V2" s/a-selftest.sh
upd >"$T/u.out" 2>&1; check "update-baseline with a new finding: REFUSED (exit 1)" 1 "$?"
check "refused update leaves the baseline byte-identical" "$before" "$(shasum "$bl")"
check "refusal says REFUSED" 1 "$(grep -c REFUSED "$T/u.out")"
mk; sut "$V1" s/a-selftest.sh
upd >/dev/null 2>&1; check "update-baseline with no baseline file and a finding: refused, no file created" 1 "$([[ -e $bl ]] && echo 0 || echo 1)"
mk; sut "$V1
$V1" s/a-selftest.sh; seed
check "two identical violations get two keys" 2 "$(grep -vc '^#' "$bl")"; check "two identical baselined: green" 0 "$(rc)"
sut "$V1
$V1
$V1" s/a-selftest.sh
check "a third identical violation is NEW: exit 1" 1 "$(rc)"

# mutations
mut() { # name, python-source substring, replacement, fixture builder fn
  local name="$1" from="$2" to="$3" fix="$4"
  if ! python3 -I - "$chk" "$T/mut.py" "$from" "$to" <<'PY'
import sys
s = open(sys.argv[1]).read()
if sys.argv[3] not in s:
    sys.exit(3)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  then echo "FAIL mutant $name: pattern not found in checker"; bad=$((bad + 1)); return; fi
  "$fix"
  local g m; g="$(SCRIPT="$chk" rc)"; m="$(SCRIPT="$T/mut.py" rc)"
  check "mutant $name: unmutated RED on its fixture" 1 "$g"; check "mutant $name: mutated passes (RED means the rule bites)" 0 "$m"
  mk; check "mutant $name: clean fixture still green" 0 "$(SCRIPT="$T/mut.py" rc)"
}
f_cpus() { mk; sut 'docker run --rm --user 1000 img true' s/a-selftest.sh; }
f_user() { mk; sut 'docker run --rm --cpus 2 img true' s/a-selftest.sh; }
f_root() { mk; sut 'docker run --rm --cpus 2 --user root img true' s/a-selftest.sh; }
f_rm()   { mk; sut 'docker run --cpus 2 --user 1000 img true' s/a-selftest.sh; }
f_wrap() { mk; printf 'x\n' > "$T/r/scripts/heavy.sh"; printf 'suite:\n\t@bash scripts/heavy.sh bash s/a-selftest.sh\nhb:\n\t@bash s/a-selftest.sh\n' > "$T/r/Makefile"; printf 'bash scripts/heavy.sh\n' > "$T/r/scripts/run-suite.sh"; }
f_rsw()  { mk; printf 'x\n' > "$T/r/scripts/heavy.sh"; printf 'suite:\n\t@bash scripts/heavy.sh bash s/a-selftest.sh\n' > "$T/r/Makefile"; }
f_reg()  { mk; sut 'docker run img true' s/a-selftest.sh; }
mut cpus   'if not re.search(r'"'"'(^|\s)--cpus(=|\s)'"'"', args):' 'if False:' f_cpus
mut user   'if not m:
        miss.append("--user")
    elif' 'if not m:
        pass
    elif' f_user
mut root   'elif re.fullmatch(' 'elif False and re.fullmatch(' f_root
mut rm     'if not re.search(r'"'"'(^|\s)--rm(\s|$)'"'"', args):' 'if False:' f_rm
mut wrapper 'if wrapper and os.path.basename(wrapper) not in body:' 'if False:' f_wrap
mut runsuite 'if os.path.isfile(rs) and' 'if False and' f_rsw
mut registry 'any(c in ("tool:docker", "tool:podman") for c in r[1:])' 'False' f_reg
f_new()   { mk; sut "$V1" s/a-selftest.sh; seed; sut "$V1
$V2" s/a-selftest.sh; }
f_stale() { mk; sut "$V1" s/a-selftest.sh; seed; sut 'true' s/a-selftest.sh; }
f_str()   { mk; sut 'echo "u:
  b
  docker run img true"' s/a-selftest.sh; }
f_hd()    { mk; sut 'cat <<'"'"'EOF'"'"'
docker run img true
EOF' s/a-selftest.sh; }
mut baseline 'new = [(k, f) for k, f in keyed if k not in base]' 'new = []' f_new
mut stale 'stale = sorted(base - cur)' 'stale = []' f_stale

# the string and heredoc rules point the other way: the fixture is green, and RED once the rule is disabled
smut() { # name, from, to, fixture fn
  local name="$1"
  if ! python3 -I - "$chk" "$T/mut.py" "$2" "$3" <<'PY'
import sys
s = open(sys.argv[1]).read()
if sys.argv[3] not in s:
    sys.exit(3)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  then echo "FAIL mutant $name: pattern not found in checker"; bad=$((bad + 1)); return; fi
  "$4"
  check "mutant $name: unmutated green" 0 "$(SCRIPT="$chk" rc)"; check "mutant $name: mutated turns RED" 1 "$(SCRIPT="$T/mut.py" rc)"
}
smut strings '        if top in ("dq", "hdu"):' '        if False:' f_str
smut heredoc 'if pending and top in CODE_KINDS:' 'if False:' f_hd

# p595 fail-closed rules: each fixture is a bypass (RED); the rule's switch flipped in a copy re-opens it (green)
f_tail()  { mk; sut 'echo "usage:
  more" ; docker run img true' s/a-selftest.sh; }
f_subst() { mk; sut 'echo "ran: $(docker run img true)"' s/a-selftest.sh; }
f_hdpos() { mk; sut 'echo "<<A"
echo '"'"'<<B'"'"'
# <<C
x=$((1<<D))
docker run img true
A
B
C
D' s/a-selftest.sh; }
f_ansi()  { mk; sut "echo \$'\\'' ; docker run img true
echo \\'" s/a-selftest.sh; }
f_eof()   { mk; sut 'echo "never closed
docker run img true' s/a-selftest.sh; }
f_shell() { mk; sut 'cat <<EOF | bash
docker run img true
EOF' s/a-selftest.sh; }
mut tail    'R_TAIL = True' 'R_TAIL = False' f_tail
mut subst   'R_SUBST = True' 'R_SUBST = False' f_subst
mut hdpos   'R_HDPOS = True' 'R_HDPOS = False' f_hdpos
mut ansi    'R_ANSI = True' 'R_ANSI = False' f_ansi
mut eof     'R_EOF = True' 'R_EOF = False' f_eof
mut shellhd 'R_SHELL = True' 'R_SHELL = False' f_shell

# --update-baseline must refuse a new finding; mutated, it accepts one
f_upd() { mk; sut "$V1" s/a-selftest.sh; seed; sut "$V1
$V2" s/a-selftest.sh; }
if python3 -I - "$chk" "$T/mut.py" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "if a.update_baseline:\n        if new:"
if a not in s:
    sys.exit(3)
open(sys.argv[2], "w").write(s.replace(a, "if a.update_baseline:\n        if False:", 1))
PY
then
  f_upd
  check "mutant update: unmutated refuses the new finding" 1 "$(SCRIPT="$chk" upd >/dev/null 2>&1; echo $?)"
  check "mutant update: mutated accepts it (RED means the refusal bites)" 0 "$(SCRIPT="$T/mut.py" upd >/dev/null 2>&1; echo $?)"
else echo "FAIL mutant update: pattern not found in checker"; bad=$((bad + 1)); fi

echo "$ok ok, $bad failed"
[[ $bad == 0 ]]
